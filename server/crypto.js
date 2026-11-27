// Crypto helpers using only Node's built-in `crypto` module.
// Exposed to Lua via exports (see server/utils.lua). No network, no eval.
const crypto = require('crypto');

const SCRYPT_N = 16384; // 16 MB memory at r=8, within Node's default limit
const SCRYPT_R = 8;
const SCRYPT_P = 1;
const KEY_LEN = 64;

/** Hash a password with scrypt and a random salt. Format: scrypt$N$salt$hash */
function hashPassword(password) {
    const salt = crypto.randomBytes(16);
    const hash = crypto.scryptSync(String(password), salt, KEY_LEN, { N: SCRYPT_N, r: SCRYPT_R, p: SCRYPT_P });
    return `scrypt$${SCRYPT_N}$${salt.toString('hex')}$${hash.toString('hex')}`;
}

/** Verify a password against a stored scrypt hash using a constant-time compare. */
function verifyPassword(password, stored) {
    try {
        const [alg, n, saltHex, hashHex] = String(stored).split('$');
        if (alg !== 'scrypt') return false;
        const expected = Buffer.from(hashHex, 'hex');
        const got = crypto.scryptSync(String(password), Buffer.from(saltHex, 'hex'), expected.length, {
            N: parseInt(n, 10), r: SCRYPT_R, p: SCRYPT_P,
        });
        return got.length === expected.length && crypto.timingSafeEqual(got, expected);
    } catch (e) {
        return false;
    }
}

/** Cryptographically random URL-safe token (default 32 bytes). */
function randomToken(bytes) {
    return crypto.randomBytes(bytes || 32).toString('base64url');
}

/** Random readable password (letters + digits, no ambiguous chars). */
function randomPassword(length) {
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnpqrstuvwxyz23456789';
    const len = length || 16;
    let out = '';
    for (let i = 0; i < len; i++) out += alphabet[crypto.randomInt(alphabet.length)];
    return out;
}

/** SHA-256 hex digest (used for session tokens and IP hashing). */
function sha256(input) {
    return crypto.createHash('sha256').update(String(input)).digest('hex');
}

// ---------------------------------------------------------------- TOTP (RFC 6238)

const B32 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ234567';

/** Encode bytes as base32 (no padding). */
function base32Encode(buf) {
    let bits = 0, value = 0, out = '';
    for (const byte of buf) {
        value = (value << 8) | byte;
        bits += 8;
        while (bits >= 5) {
            out += B32[(value >>> (bits - 5)) & 31];
            bits -= 5;
        }
    }
    if (bits > 0) out += B32[(value << (5 - bits)) & 31];
    return out;
}

/** Decode base32 text to bytes. */
function base32Decode(str) {
    let bits = 0, value = 0;
    const out = [];
    for (const ch of String(str).toUpperCase().replace(/[^A-Z2-7]/g, '')) {
        value = (value << 5) | B32.indexOf(ch);
        bits += 5;
        if (bits >= 8) {
            out.push((value >>> (bits - 8)) & 255);
            bits -= 8;
        }
    }
    return Buffer.from(out);
}

/** New random TOTP secret (base32, 160 bits). */
function totpSecret() {
    return base32Encode(crypto.randomBytes(20));
}

/** 6-digit code for a secret and time step counter. */
function hotp(secret, counter) {
    const buf = Buffer.alloc(8);
    buf.writeBigUInt64BE(BigInt(counter));
    const hmac = crypto.createHmac('sha1', base32Decode(secret)).update(buf).digest();
    const offset = hmac[hmac.length - 1] & 0xf;
    const bin = ((hmac[offset] & 0x7f) << 24) | (hmac[offset + 1] << 16) | (hmac[offset + 2] << 8) | hmac[offset + 3];
    return String(bin % 1000000).padStart(6, '0');
}

/**
 * Verify a TOTP code (+-1 step window). Returns the matched counter, or -1 when invalid.
 * Lua uses the counter to reject a code that was already used.
 */
function totpVerify(secret, code) {
    code = String(code || '').replace(/\s/g, '');
    if (!/^\d{6}$/.test(code)) return -1;
    const now = Math.floor(Date.now() / 30000);
    for (let i = -1; i <= 1; i++) {
        const expected = Buffer.from(hotp(secret, now + i));
        const given = Buffer.from(code);
        if (crypto.timingSafeEqual(expected, given)) return now + i;
    }
    return -1;
}

exports('hashPassword', hashPassword);
exports('verifyPassword', verifyPassword);
exports('randomToken', randomToken);
exports('randomPassword', randomPassword);
exports('sha256', sha256);
exports('totpSecret', totpSecret);
exports('totpVerify', totpVerify);
