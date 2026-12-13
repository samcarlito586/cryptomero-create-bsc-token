# Cryptomero BEP-20 Token Creator

A no-code BEP-20 token creator built on **BNB Smart Chain (BSC)**: anyone can launch a token, open its PancakeSwap V2 market and lock its liquidity with PinkLock, all from their own wallet, at [cryptomero.com](https://cryptomero.com/en/create-bep20-token-bnb-chain-bsc/).

This repository holds the official smart contracts deployed on BNB Smart Chain by the tool, with the exact compiler settings of the verified bytecode, the BNB Chain network configuration and a script that checks any token on BSC against this source code.

## Technology Stack

- **Blockchain:** BNB Smart Chain (BSC) mainnet and testnet
- **Smart Contracts:** Solidity 0.8.19 (optimizer enabled, 200 runs, EVM version `paris`), no external libraries
- **DEX integration:** PancakeSwap V2 (router, factory, WBNB pair)
- **Liquidity lock:** PinkLock V2 on BNB Smart Chain
- **Frontend:** WordPress plugin (PHP) + vanilla JavaScript, EIP-1193 / EIP-6963 wallets and WalletConnect
- **Development:** solc-js, Hardhat configuration, BscScan verification

## Supported Networks

| Network | Chain ID | RPC (public) | Explorer |
|---|---|---|---|
| BNB Smart Chain Mainnet | 56 | https://bsc-dataseed.bnbchain.org | https://bscscan.com |
| BNB Smart Chain Testnet | 97 | https://data-seed-prebsc-1-s1.bnbchain.org:8545 | https://testnet.bscscan.com |

The full network configuration is in [`bnbconfig.json`](bnbconfig.json) and [`hardhat.config.js`](hardhat.config.js).

## Contract Addresses

There is no factory contract: every token is deployed as **its own contract**, straight from its creator's wallet, from one of the two templates in [`contracts/`](contracts/). The service fee is paid inside the deployment transaction.

| Network | Core Contract | Token Contract | Router / Locker |
|---|---|---|---|
| BNB Mainnet | — (one contract per token) | [`0x39Cc93B1047a6E947A4Bb5576CDafc4DC2770Ddc`](https://bscscan.com/address/0x39Cc93B1047a6E947A4Bb5576CDafc4DC2770Ddc) (CTBMulti reference deployment) | PancakeSwap V2 Router [`0x10ED43C718714eb63d5aA57B78B54704E256024E`](https://bscscan.com/address/0x10ED43C718714eb63d5aA57B78B54704E256024E) · PinkLock V2 [`0x407993575c91ce7643a4d4cCACc9A98c36eE1BBE`](https://bscscan.com/address/0x407993575c91ce7643a4d4cCACc9A98c36eE1BBE) |
| BNB Testnet | — (one contract per token) | created on demand (free test mode) | PancakeSwap V2 Router [`0xD99D1c33F9fC3444f8101754aBC46c52416550D1`](https://testnet.bscscan.com/address/0xD99D1c33F9fC3444f8101754aBC46c52416550D1) · PinkLock [`0x5E5b9bE5fd939c578ABE5800a90C566eeEbA44a5`](https://testnet.bscscan.com/address/0x5E5b9bE5fd939c578ABE5800a90C566eeEbA44a5) |

The reference deployment matches `contracts/CTBMulti.sol` byte for byte, metadata hash included (see [Verify a token](#verify-a-token-against-this-source)).

## Contracts

| File | What it is |
|---|---|
| [`contracts/CTBToken.sol`](contracts/CTBToken.sol) | Fixed-supply BEP-20 with no owner, no mint, no freeze and no tax. The only creator action is opening the market, once. |
| [`contracts/CTBMulti.sol`](contracts/CTBMulti.sol) | BEP-20 with optional features chosen at creation: mint, burn, pause, blacklist, anti-whale limits, trading switch, buy / sell / transfer taxes (25% maximum), automatic liquidity, burn share and BNB rewards for holders. |

Both templates include `openMarket()`: in **one transaction** it pays the service fee, creates the token / WBNB pair on PancakeSwap V2, adds the liquidity, then keeps, burns or locks the LP tokens in PinkLock in the creator's name.

## Features

- **One-signature launch on BNB Smart Chain:** the token is deployed from the creator's wallet; the fee is paid in the same transaction, or nothing happens.
- **PancakeSwap V2 market in one transaction:** pair, liquidity and LP fate (kept, burned or locked in PinkLock V2) handled by `openMarket()`.
- **Optional tokenomics:** buy, sell and transfer taxes capped at 25%, split between automatic liquidity, burn, BNB rewards for holders and up to five wallets.
- **Hard limits in the contract:** the owner can change the taxes but never above the 25% cap written in the code; ownership can be renounced from the "Manage my token" area.
- **Gas-aware design for BSC:** the fixed-supply template has no owner logic at all; options are packed into a single `config` word.
- **Free test mode on BSC Testnet** (chain ID 97) before spending real BNB.
- **Verified source:** every token is submitted to BscScan for verification automatically after creation.

## Build

```bash
npm install
npm run compile
```

`scripts/compile.js` uses solc 0.8.19 with the settings of [`bnbconfig.json`](bnbconfig.json) and writes the ABI and bytecode to `build/`. The standard JSON input used for verification on BscScan is in [`verification/standard-json-input.json`](verification/standard-json-input.json).

## Verify a token against this source

```bash
npm run compile
node scripts/compare-onchain.js 0x39Cc93B1047a6E947A4Bb5576CDafc4DC2770Ddc
# 0x39Cc… on BNB Smart Chain Mainnet matches CTBMulti.sol byte for byte (metadata hash included).
```

Add `bscTestnet` as a second argument for a token on BSC Testnet.

## Security

- No proxy, no upgrade function: a deployed token's code never changes.
- Tax rates are capped in the contract (`MAX_TAX_BPS = 2500`).
- The fixed-supply template (`CTBToken`) has no privileged function apart from the one-time market opening.

To report a security issue, write to contact@cryptomero.com.

## Links

- Website: https://cryptomero.com/en/create-bep20-token-bnb-chain-bsc/
- X: https://x.com/cryptomer0

## License

[MIT](LICENSE)
