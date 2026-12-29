#!/usr/bin/env python3
"""Validate a BIP39 mnemonic (English word list, including its checksum).

Used by 'bitstack phoenixd up --words'; standard library only. Reads the
mnemonic on stdin, never from argv, and prints it lowercase and
single-spaced. On failure prints one line to stderr and exits 1. The words
themselves are never included in an error.
"""
import hashlib
import os
import sys

WORDLIST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "bip39-english.txt")


def main():
    words = sys.stdin.read().lower().split()
    if len(words) not in (12, 15, 18, 21, 24):
        sys.exit(f"expected 12, 15, 18, 21 or 24 words, found {len(words)}")
    with open(WORDLIST, encoding="ascii") as f:
        index = {word: i for i, word in enumerate(f.read().split())}
    unknown = [str(n) for n, word in enumerate(words, 1) if word not in index]
    if unknown:
        sys.exit(f"not in the BIP39 English word list: word number {', '.join(unknown)}")

    bits = "".join(f"{index[word]:011b}" for word in words)
    checksum_len = len(bits) // 33
    entropy = int(bits[:-checksum_len], 2).to_bytes(checksum_len * 4, "big")
    digest = f"{hashlib.sha256(entropy).digest()[0]:08b}"
    if bits[-checksum_len:] != digest[:checksum_len]:
        sys.exit("checksum does not match: a word is wrong or out of order")
    print(" ".join(words))


if __name__ == "__main__":
    main()
