// Compiles the BNB Smart Chain contracts with the exact settings used for
// the deployed, verified bytecode (solc 0.8.19, optimizer 200 runs, EVM
// version "paris"). Output: build/<Contract>.json (ABI + bytecode).
//
//   npm install
//   npm run compile
const fs = require('fs');
const path = require('path');
const solc = require('solc');

const racine = path.join(__dirname, '..');
const bnb = require(path.join(racine, 'bnbconfig.json'));

if (solc.version().indexOf(bnb.compiler.solc) !== 0) {
  console.error('solc ' + bnb.compiler.solc + ' expected, found ' + solc.version());
  process.exit(1);
}

const sources = {};
for (const f of fs.readdirSync(path.join(racine, 'contracts'))) {
  if (f.endsWith('.sol')) {
    sources['contracts/' + f] = { content: fs.readFileSync(path.join(racine, 'contracts', f), 'utf8') };
  }
}

const input = {
  language: 'Solidity',
  sources,
  settings: {
    optimizer: bnb.compiler.optimizer,
    evmVersion: bnb.compiler.evmVersion,
    outputSelection: { '*': { '*': ['abi', 'evm.bytecode.object', 'evm.deployedBytecode.object', 'evm.deployedBytecode.immutableReferences'] } },
  },
};

const out = JSON.parse(solc.compile(JSON.stringify(input)));
const erreurs = (out.errors || []).filter((e) => e.severity === 'error');
(out.errors || []).forEach((e) => console.error(e.formattedMessage.trim()));
if (erreurs.length) { process.exit(1); }

fs.mkdirSync(path.join(racine, 'build'), { recursive: true });
for (const [fichier, contrats] of Object.entries(out.contracts)) {
  for (const [nom, c] of Object.entries(contrats)) {
    if (!/^CTB/.test(nom)) { continue; }
    fs.writeFileSync(path.join(racine, 'build', nom + '.json'), JSON.stringify({
      contractName: nom,
      sourceName: fichier,
      compiler: 'solc ' + solc.version(),
      chainIds: [bnb.networks.bsc.chainId, bnb.networks.bscTestnet.chainId],
      abi: c.abi,
      bytecode: '0x' + c.evm.bytecode.object,
      deployedBytecode: '0x' + c.evm.deployedBytecode.object,
      immutableReferences: c.evm.deployedBytecode.immutableReferences || {},
    }, null, 2));
    console.log(nom + ': ' + c.evm.deployedBytecode.object.length / 2 + ' bytes of runtime code');
  }
}
