#!/usr/bin/env node
/* Set (or change) the web console password:  node set-password.js [config-file]   (run as root; reads the password from the terminal or $PAC_PASSWORD)
 * Stores only a salted scrypt hash in the config file. Restart the console afterwards: systemctl restart pi-agent-console */
'use strict';
const fs = require('fs'), crypto = require('crypto'), readline = require('readline');
const file = process.argv[2] || process.env.PAC_CONFIG || '/etc/pi-agent-console/config.json';
function save(pw) {
  if (!pw || pw.length < 10) { console.error('Use at least 10 characters (a long passphrase is best).'); process.exit(1); }
  let cfg = {}; try { cfg = JSON.parse(fs.readFileSync(file, 'utf8')); } catch (e) { }
  const salt = crypto.randomBytes(16);
  cfg.passwordHash = 'scrypt:' + salt.toString('hex') + ':' + crypto.scryptSync(pw, salt, 32).toString('hex');
  if (!cfg.secret) cfg.secret = crypto.randomBytes(32).toString('hex');
  const mode = (() => { try { return fs.statSync(file).mode & 0o777; } catch (e) { return 0o640; } })();
  fs.writeFileSync(file, JSON.stringify(cfg, null, 2) + '\n', { mode }); console.log('Password saved to ' + file + '. Restart the console to apply it.');
}
if (process.env.PAC_PASSWORD) save(process.env.PAC_PASSWORD);
else { const rl = readline.createInterface({ input: process.stdin, output: process.stdout, terminal: false }); process.stdout.write('New console password: '); rl.once('line', l => { rl.close(); save(l.trim()); }); }
