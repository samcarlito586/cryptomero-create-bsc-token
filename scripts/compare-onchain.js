// Checks that a token deployed on BNB Smart Chain comes from this source
// code: compares its runtime bytecode with build/CTBToken.json and
// build/CTBMulti.json, byte for byte (only the immutable slots, set at
// deployment, are masked). Run `npm run compile` first. Node 18+.
//
//   node scripts/compare-onchain.js 0x39Cc93B1047a6E947A4Bb5576CDafc4DC2770Ddc
//   node scripts/compare-onchain.js 0x... bscTestnet
const fs = require('fs');
const path = require('path');

const racine = path.join(__dirname, '..');
const bnb = require(path.join(racine, 'bnbconfig.json'));
const adresse = process.argv[2];
const reseau = process.argv[3] || 'bsc';

if (!/^0x[0-9a-fA-F]{40}$/.test(adresse || '') || !bnb.networks[reseau]) {
  console.error('Usage: node scripts/compare-onchain.js <address> [bsc|bscTestnet]');
  process.exit(1);
}

(async () => {
  const rep = await fetch(bnb.networks[reseau].rpcUrls[0], {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ jsonrpc: '2.0', id: 1, method: 'eth_getCode', params: [adresse, 'latest'] }),
  }).then((r) => r.json());
  const chaine = String(rep.result || '').replace(/^0x/, '');
  if (!chaine) {
    console.error('No contract code at ' + adresse + ' on ' + bnb.networks[reseau].name);
    process.exit(1);
  }

  let trouve = false;
  for (const nom of ['CTBToken', 'CTBMulti']) {
    const f = path.join(racine, 'build', nom + '.json');
    if (!fs.existsSync(f)) { console.error('Missing ' + f + ': run npm run compile'); process.exit(1); }
    const b = JSON.parse(fs.readFileSync(f, 'utf8'));
    let compile = b.deployedBytecode.replace(/^0x/, '');
    let deploye = chaine;
    if (compile.length !== deploye.length) { continue; }
    for (const refs of Object.values(b.immutableReferences)) {
      for (const r of refs) {
        const zeros = '0'.repeat(r.length * 2);
        compile = compile.slice(0, r.start * 2) + zeros + compile.slice((r.start + r.length) * 2);
        deploye = deploye.slice(0, r.start * 2) + zeros + deploye.slice((r.start + r.length) * 2);
      }
    }
    if (compile === deploye) {
      console.log(adresse + ' on ' + bnb.networks[reseau].name + ' matches ' + nom + '.sol byte for byte (metadata hash included).');
      trouve = true;
    }
  }
  if (!trouve) {
    console.log(adresse + ' does not match CTBToken.sol or CTBMulti.sol.');
    process.exit(2);
  }
})();
