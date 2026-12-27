#!/usr/bin/env python3
"""Build a multisig output descriptor from hardware wallet key exports.

Used by 'bitstack multisig'; standard library only. Prints a JSON object
{descriptor, keys, warnings} on stdout. The descriptor has no checksum:
bitcoind validates it and computes that. On failure prints one line to
stderr and exits 1. File contents are never echoed.
"""
import argparse
import hashlib
import json
import os
import re
import sys

B58 = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
XPUB = bytes.fromhex("0488b21e")
# Mainnet public versions: xpub, then SLIP-132 ypub, zpub, Ypub, Zpub.
MAINNET = {XPUB} | {bytes.fromhex(v) for v in ("049d7cb2", "04b24746", "0295b43f", "02aa7ed3")}
# BIP-341 point with no known private key: disables the taproot key path.
NUMS = "50929b74c1a04954b78b4b6035e97a5e078a5a0f28ec96d547bfee9ace803ac0"
MAX_FILE = 1 << 20

KEY_RE = re.compile(r"\[([0-9a-fA-F]{8})((?:/\d+['hH]?)+)\]\s*([A-Za-z]pub[%s]{100,112})" % B58)
PRV_RE = re.compile(r"[A-Za-z]prv[%s]{100,112}" % B58)
PUB_RE = re.compile(r"[A-Za-z]pub[%s]{100,112}" % B58)
PATH_RE = re.compile(r"(m/)?\d+['hH]?(/\d+['hH]?)*")

PUB_NAMES = ("xpub", "ExtPubKey", "extendedPublicKey")
PATH_NAMES = ("deriv", "derivation", "path", "bip32Path", "derivationPath", "AccountKeyPath")
FP_NAMES = ("root_fingerprint", "MasterFingerprint", "masterFingerprint",
            "rootFingerprint", "fingerprint", "xfp")


class Failure(Exception):
    pass


def norm_path(path):
    path = path[2:] if path.startswith("m/") else path.lstrip("/")
    return path.replace("'", "h").replace("H", "h")


def decode_xpub(text):
    num = 0
    for char in text:
        num = num * 58 + B58.index(char)
    try:
        raw = num.to_bytes(82, "big")
    except OverflowError:
        raise Failure("malformed extended public key") from None
    body, check = raw[:78], raw[78:]
    if hashlib.sha256(hashlib.sha256(body).digest()).digest()[:4] != check:
        raise Failure("extended public key has a bad checksum (truncated or mistyped?)")
    if body[:4] not in MAINNET:
        raise Failure("extended public key is not a mainnet key")
    if body[45] not in (2, 3):
        raise Failure("malformed extended public key")
    return body[4:]


def encode_xpub(payload):
    body = XPUB + payload
    num = int.from_bytes(body + hashlib.sha256(hashlib.sha256(body).digest()).digest()[:4], "big")
    out = ""
    while num:
        num, rem = divmod(num, 58)
        out = B58[rem] + out
    return out


def check_path(payload, fp, path):
    """The key itself records its depth, last path step, and parent."""
    steps = path.split("/")
    last = int(steps[-1].rstrip("h")) + (0x80000000 if steps[-1].endswith("h") else 0)
    if payload[0] != len(steps) or int.from_bytes(payload[5:9], "big") != last:
        raise Failure(f"key for {fp} does not match its stated path m/{path}")
    if payload[0] == 1 and payload[1:5].hex() != fp:
        raise Failure(f"key at m/{path} does not belong to fingerprint {fp}")


def scan_json(node, found, fp=None):
    """Append (fingerprint or None, path, pubkey text) for every key in node."""
    if isinstance(node, list):
        for item in node:
            scan_json(item, found, fp)
    elif isinstance(node, dict):
        # The outermost fingerprint is the master's. Coldcard's generic export
        # nests an "xfp" beside each key that is that child key's own.
        if fp is None:
            for name in FP_NAMES:
                value = node.get(name)
                if isinstance(value, str) and re.fullmatch(r"[0-9a-fA-F]{8}", value):
                    fp = value.lower()
                    break
        pub = next((node[n] for n in PUB_NAMES if isinstance(node.get(n), str)), None)
        path = next((node[n] for n in PATH_NAMES if isinstance(node.get(n), str)), None)
        pairs = [(path, pub)]
        # Coldcard multisig export: "p2wsh_deriv": path, "p2wsh": key
        pairs += [(v, node.get(k[:-6])) for k, v in node.items() if k.endswith("_deriv")]
        for path, pub in pairs:
            if (isinstance(path, str) and isinstance(pub, str)
                    and PATH_RE.fullmatch(path) and PUB_RE.fullmatch(pub)):
                found.append((fp, norm_path(path), pub))
        for value in node.values():
            scan_json(value, found, fp)


def scan_file(path):
    with open(path, "rb") as handle:
        raw = handle.read(MAX_FILE + 1)
    if len(raw) > MAX_FILE:
        raise Failure("too large to be a key export")
    try:
        text = raw.decode("utf-8-sig")
    except UnicodeDecodeError:
        raise Failure("not a text file") from None
    if PRV_RE.search(text):
        raise Failure("contains an extended PRIVATE key; export the public key instead")
    found = []
    try:
        scan_json(json.loads(text), found)
    except (ValueError, RecursionError):
        pass
    found += [(m[1].lower(), norm_path(m[2]), m[3]) for m in KEY_RE.finditer(text)]
    usable = [(fp, p, decode_xpub(k)) for fp, p, k in found if fp not in (None, "00000000")]
    if not usable:
        if PUB_RE.search(text):
            raise Failure("has a public key but not its master fingerprint and path")
        raise Failure("no extended public key found")
    return usable


def list_files(paths):
    """Yield (file, named explicitly) for each input."""
    for path in paths:
        if os.path.isdir(path):
            for name in sorted(os.listdir(path)):
                full = os.path.join(path, name)
                if not name.startswith(".") and os.path.isfile(full):
                    yield full, False
        else:
            yield path, True


def choose(fp, keys, taproot, warnings):
    """Pick the one key of device fp (path -> payload) meant for this script."""
    want = "3h" if taproot else "2h"
    exact = [p for p in keys if re.fullmatch(r"48h/0h/\d+h/" + want, p)]
    if len(exact) == 1:
        return exact[0]
    if exact:
        raise Failure(f"{fp} has keys for several accounts ({', '.join('m/' + p for p in exact)}); "
                      "supply only one")
    # Never fall back to a single-signature key, or to one for another script.
    other = [p for p in keys if p.split("/")[0] not in ("44h", "48h", "49h", "84h", "86h")]
    if taproot:
        other = [p for p in keys if re.fullmatch(r"48h/0h/\d+h/2h", p)] or other
    if len(other) != 1:
        raise Failure(f"{fp} has no multisig key at m/48h/0h/0h/{want} "
                      f"(found: {', '.join('m/' + p for p in keys)}); "
                      "export the multisig key from the device")
    warnings.append(f"{fp}: using m/{other[0]}, not the standard m/48h/0h/0h/{want}; "
                    "check that the device can sign with it")
    return other[0]


def build(args):
    match = re.fullmatch(r"(\d{1,2})(?:-?of-?|/)(\d{1,2})", args.quorum)
    if not match:
        raise Failure(f"invalid quorum '{args.quorum}'; use the form 2of3")
    need, total = int(match[1]), int(match[2])
    if not (1 <= need <= total and 2 <= total <= 15):
        raise Failure(f"invalid quorum '{args.quorum}'; needs 2 to 15 keys, and no more "
                      "signatures than keys")

    warnings, devices, sources = [], {}, {}
    for path, explicit in list_files(args.paths):
        try:
            usable = scan_file(path)
        except Failure as exc:
            # Unrelated files in a directory are skipped; bad keys never are.
            if explicit or not str(exc).startswith(("no ext", "not a text", "too large")):
                raise Failure(f"{path}: {exc}") from None
            warnings.append(f"skipped {path}: {exc}")
            continue
        for fp, keypath, payload in usable:
            if devices.setdefault(fp, {}).setdefault(keypath, payload) != payload:
                raise Failure(f"{path}: a different key for {fp} at m/{keypath} "
                              "was found in another place")
            sources.setdefault((fp, keypath), path)

    if len(devices) != total:
        raise Failure(f"{match[1]}of{match[2]} needs keys from {total} devices, but found "
                      f"{len(devices)}: {', '.join(sorted(devices)) or 'none'}")

    keys = []
    for fp in sorted(devices):
        keypath = choose(fp, devices[fp], args.taproot, warnings)
        payload = devices[fp][keypath]
        check_path(payload, fp, keypath)
        keys.append((fp, keypath, payload))
    if len({payload[41:] for _, _, payload in keys}) != total:
        raise Failure("two devices supplied the same key")

    exprs = ",".join(f"[{fp}/{p}]{encode_xpub(k)}/<0;1>/*" for fp, p, k in keys)
    if args.taproot:
        descriptor = f"tr({NUMS},sortedmulti_a({need},{exprs}))"
    else:
        descriptor = f"wsh(sortedmulti({need},{exprs}))"
    return {
        "descriptor": descriptor,
        "keys": [{"fingerprint": fp, "path": "m/" + p, "file": sources[fp, p]} for fp, p, _ in keys],
        "warnings": warnings,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--taproot", action="store_true")
    parser.add_argument("quorum")
    parser.add_argument("paths", nargs="+")
    try:
        print(json.dumps(build(parser.parse_args())))
    except Failure as exc:
        print(exc, file=sys.stderr)
        return 1
    except OSError as exc:
        print(f"{exc.filename}: {exc.strerror}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
