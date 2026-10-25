// Deployment tool only. The deployed login implementation is Uno PBKDF2.
import { randomBytes, pbkdf2Sync } from 'node:crypto';
const password = process.env.DASHBOARD_NEW_PASSWORD;
if (!password || password.length > 1024) throw new Error('Set DASHBOARD_NEW_PASSWORD to 1..1024 characters');
const iterations = 210000;
const salt = randomBytes(32);
const hash = pbkdf2Sync(password, salt, iterations, 32, 'sha256');
console.log(`DASHBOARD_PASSWORD_SALT_BASE64=${salt.toString('base64')}\nDASHBOARD_PASSWORD_HASH_BASE64=${hash.toString('base64')}\nDASHBOARD_PASSWORD_ITERATIONS=${iterations}`);
