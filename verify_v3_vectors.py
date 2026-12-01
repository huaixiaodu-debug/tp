"""Independent verification of V2_3 crypto against OpenNinebot frozen vectors."""
import hashlib
import json
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes

ROOT = "C:/Users/Administrator/WorkBuddy/2026-12-01-16-47-19/gen3-research"


def aes_block(key: bytes, block: bytes) -> bytes:
    c = Cipher(algorithms.AES(key), modes.ECB())
    e = c.encryptor()
    return e.update(block) + e.finalize()


def counter_block(counter: int, auth: bytes, index: int) -> bytearray:
    r = bytearray(16)
    r[0] = 1
    for i in range(4):
        r[1 + i] = (counter >> (24 - 8 * i)) & 0xFF
    r[5:13] = auth[:8]
    r[15] = index
    return r


def authenticated_tag(key: bytes, plain: bytes, header: int, counter: int, auth: bytes) -> bytes:
    initial = counter_block(counter, auth, 0)
    initial[0] = 0x59
    body = len(plain) - header
    initial[14] = (body >> 8) & 0xFF
    initial[15] = body & 0xFF
    state = bytearray(aes_block(key, bytes(initial)))
    def mix(data: bytes):
        nonlocal state
        for i, b in enumerate(data):
            state[i] ^= b
        state = bytearray(aes_block(key, bytes(state)))
    mix(plain[:header])
    for off in range(header, len(plain), 16):
        mix(plain[off:off + 16])
    mask = aes_block(key, bytes(counter_block(counter, auth, 0)))
    return bytes(state[i] ^ mask[i] for i in range(4))


def xor_body(key: bytes, data: bytes, header: int, body: int, counter: int, auth: bytes) -> bytes:
    out = bytearray(data)
    for off in range(0, body, 16):
        block = counter_block(counter, auth, off // 16 + 1)
        mask = aes_block(key, bytes(block))
        n = min(16, body - off)
        for i in range(n):
            out[header + off + i] ^= mask[i]
    return bytes(out)


def cipher_encrypt(key1: bytes, key2: bytes, auth: bytes, counter: int, plain: bytes) -> bytes:
    key = hashlib.sha1(key1 + key2).digest()[:16]
    header = 4 if plain[:2] == b"\xaa\x55" else 3
    result = bytearray(plain[:header])
    body = len(plain) - header
    nxt = counter
    if nxt > 0:
        nxt += 1
        tag = authenticated_tag(key, plain, header, nxt, auth)
        enc = xor_body(key, plain, header, body, nxt, auth)
        result.extend(enc[header:])
        result.extend(tag)
        result.extend([(nxt >> 8) & 0xFF, nxt & 0xFF])
    else:
        firmware = bytes.fromhex("97CFB802844143DE56002B3B34780A5D")
        mask = aes_block(key, firmware)
        checksum = 0
        for i in range(body):
            v = plain[header + i]
            checksum += v
            result.append(v ^ mask[i % 16])
        cs = (~checksum) & 0xFFFF
        result.extend([0, 0, 0, 0, 0, 0])
        result[len(plain) + 2] = cs & 0xFF
        result[len(plain) + 3] = (cs >> 8) & 0xFF
    return bytes(result)


def build_challenge(app_enc_hex: str, unix_seconds: int, nonce8: bytes) -> bytes:
    key = bytes.fromhex(app_enc_hex)
    assert len(key) == 16 and len(nonce8) == 8
    plain = bytes([0x0C, 0x04]) + (unix_seconds & 0xFFFFFFFF).to_bytes(4, "little")
    flags = ((16 - 2) // 2) << 3 | (15 - 8 - 1)
    b0 = bytearray([flags]) + nonce8 + len(plain).to_bytes(7, "big")
    mac = bytearray(aes_block(key, bytes(b0)))
    for i, b in enumerate(plain):
        mac[i] ^= b
    mac = bytearray(aes_block(key, bytes(mac)))

    a0 = bytearray([15 - 8 - 1]) + nonce8 + (0).to_bytes(7, "big")
    s0 = aes_block(key, bytes(a0))
    tag = bytes(mac[i] ^ s0[i] for i in range(16))

    sealed = bytearray()
    for off in range(0, len(plain), 16):
        ai = bytearray([15 - 8 - 1]) + nonce8 + (off // 16 + 1).to_bytes(7, "big")
        si = aes_block(key, bytes(ai))
        for i, b in enumerate(plain[off:off + 16]):
            sealed.append(b ^ si[i])
    sealed.extend(tag)
    assert len(sealed) == 22
    out = bytearray([0x13, 0x16]) + sealed + bytearray([0x02, 0x08]) + nonce8
    return bytes(out)


def main():
    d = json.load(open(f"{ROOT}/v3-common-wire-validation.json", encoding="utf-8"))
    print(f"== CommonFrameCipher: {len(d['cases'])} cases ==")
    ok = 0
    for i, c in enumerate(d["cases"]):
        k1 = bytes.fromhex(c["key1_hex"])
        k2 = bytes.fromhex(c["key2_hex"])
        au = bytes.fromhex(c["auth_hex"])
        plain = bytes.fromhex(c["plaintext_hex"])
        got = cipher_encrypt(k1, k2, au, c["initial_counter"], plain)
        exp = bytes.fromhex(c["original_cipher"]["bytes_hex"])
        match = got == exp
        ok += match
        if not match:
            print(f"  case {i} counter={c['initial_counter']} MISMATCH")
            print(f"    got {got.hex()}")
            print(f"    exp {exp.hex()}")
    print(f"  matched {ok}/{len(d['cases'])}")

    print("== 6005 challenge vector ==")
    app_enc = "000102030405060708090A0B0C0D0E0F"
    nonce = bytes.fromhex("0001020304050607")
    # The frozen byte is a synthetic vector from notes.md section 5; verify structure only.
    payload = build_challenge(app_enc, 0, nonce)
    print(f"  built {len(payload)}B: {payload.hex()}")
    assert payload[:2] == b"\x13\x16" and payload[24:26] == b"\x02\x08"
    print("  TLV structure OK")

    print("== challenge frame checksum ==")
    wire = bytes.fromhex("5aa5003e6005005cff")
    cs = (~sum(wire[2:-2])) & 0xFFFF
    print(f"  computed {cs:04x}, embedded {wire[-2] | (wire[-1] << 8):04x}")
    assert cs == (wire[-2] | (wire[-1] << 8))
    print("  checksum OK")


if __name__ == "__main__":
    main()
