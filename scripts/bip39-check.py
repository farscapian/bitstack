#!/usr/bin/env python3
"""Validate or generate a BIP39 mnemonic (English word list, with checksum).

Used by 'bitstack phoenixd up --words'; standard library only. Reads the
mnemonic on stdin, never from argv, and prints it lowercase and
single-spaced. With --generate NETWORK, prints a new 12-word mnemonic instead,
for test networks only: mainnet seeds must come from the user. On failure prints one line to stderr and exits 1. The words
themselves are never included in an error.
"""
import hashlib
import os
import secrets
import sys

WORDLIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "bip39-english.txt")
GENERATE_NETWORKS = ("regtest", "testnet")


def load_wordlist():
    with open(WORDLIST, encoding="ascii") as f:
        return f.read().split()


def checksum(entropy):
    """The first bit of the entropy's SHA256 per 4 bytes, as a bit string."""
    return f"{hashlib.sha256(entropy).digest()[0]:08b}"[:len(entropy) // 4]


def generate(network):
    if network not in GENERATE_NETWORKS:
        sys.exit(f"refusing to generate a seed for {network}: only for {', '.join(GENERATE_NETWORKS)}")
    entropy = secrets.token_bytes(16)
    bits = f"{int.from_bytes(entropy, 'big'):0128b}" + checksum(entropy)
    wordlist = load_wordlist()
    print(" ".join(wordlist[int(bits[i:i + 11], 2)] for i in range(0, len(bits), 11)))


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--generate":
        return generate(sys.argv[2])
    if len(sys.argv) != 1:
        sys.exit("usage: bip39-check.py [--generate NETWORK]")

    words = sys.stdin.read().lower().split()
    if len(words) not in (12, 15, 18, 21, 24):
        sys.exit(f"expected 12, 15, 18, 21 or 24 words, found {len(words)}")
    index = {word: i for i, word in enumerate(load_wordlist())}
    unknown = [str(n) for n, word in enumerate(words, 1) if word not in index]
    if unknown:
        sys.exit(f"not in the BIP39 English word list: word number {', '.join(unknown)}")

    bits = "".join(f"{index[word]:011b}" for word in words)
    checksum_len = len(bits) // 33
    entropy = int(bits[:-checksum_len], 2).to_bytes(checksum_len * 4, "big")
    if bits[-checksum_len:] != checksum(entropy):
        sys.exit("checksum does not match: a word is wrong or out of order")
    print(" ".join(words))


if __name__ == "__main__":
    main()
