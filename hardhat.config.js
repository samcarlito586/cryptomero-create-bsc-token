// Hardhat configuration for the Cryptomero BEP-20 Token Creator.
// The contracts are built for and deployed on BNB Smart Chain (BSC):
// mainnet (chain ID 56) and testnet (chain ID 97). Same compiler settings
// as the verified contracts on BscScan: solc 0.8.19, optimizer 200 runs,
// EVM version "paris".
const bnb = require('./bnbconfig.json');

const accounts = process.env.PRIVATE_KEY ? [process.env.PRIVATE_KEY] : [];

module.exports = {
  solidity: {
    version: bnb.compiler.solc,
    settings: {
      optimizer: bnb.compiler.optimizer,
      evmVersion: bnb.compiler.evmVersion,
    },
  },
  defaultNetwork: 'hardhat',
  networks: {
    // BNB Smart Chain mainnet
    bsc: {
      url: process.env.BSC_RPC_URL || bnb.networks.bsc.rpcUrls[0],
      chainId: bnb.networks.bsc.chainId,
      accounts,
    },
    // BNB Smart Chain testnet (free tBNB from the BNB Chain faucet)
    bscTestnet: {
      url: process.env.BSC_TESTNET_RPC_URL || bnb.networks.bscTestnet.rpcUrls[0],
      chainId: bnb.networks.bscTestnet.chainId,
      accounts,
    },
  },
  // Source verification on BscScan (Etherscan API v2, chain IDs 56 and 97).
  etherscan: {
    apiKey: process.env.BSCSCAN_API_KEY || '',
  },
};
