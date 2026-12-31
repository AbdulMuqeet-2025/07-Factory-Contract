# Assignment 07 — Factory Contract

`TokenNFTFactory.createSuite` deploys a complete, working suite in one
transaction: an ERC-20 token, an ERC-721 collection, and a marketplace
wired to both. The creator receives the whole token supply and owns the
NFT collection and marketplace. Every suite is recorded against its
creator and a `SuiteCreated` event is emitted.

## Contracts (`src/TokenNFTFactory.sol`)

- `FactoryERC20` — real ERC-20 (OpenZeppelin): `transfer`, `approve`,
  `allowance`, `decimals` (18), `totalSupply`. Fixed initial supply
  minted to the creator; empty name/symbol, zero supply and zero
  recipient revert.
- `FactoryNFT` — real ERC-721 (OpenZeppelin `ERC721` +
  `ERC721URIStorage`): `ownerOf`, `balanceOf`, transfers, approvals,
  `tokenURI`. Only the suite owner can mint (`mint(to)` /
  `mint(to, uri)`); there is no permissionless mint.
- `FactoryMarketplace` — working marketplace for that suite: `list`
  (price > 0, non-custodial, approve the marketplace first),
  `cancelListing` (seller only) and `buy`, all paid in the suite's
  ERC-20. A platform fee (`feeBps`, default 250 = 2.5%, suite-owner
  settable up to the 10% cap) goes to the suite owner. Seller proceeds
  and fees are pull-payments collected with `withdrawProceeds`, so
  funds are never locked. Reentrancy-guarded, checks-effects-
  interactions, `SafeERC20` with a balance-delta check (fee-on-transfer
  tokens revert rather than underpay).
- `TokenNFTFactory` — validates inputs (empty token/NFT name or symbol
  and zero supply revert before anything is deployed), deploys the
  suite, records it per creator. `getDeployments(creator)` returns all
  suites; `deploymentCount(creator)` and
  `getDeploymentsPaginated(creator, offset, limit)` give paginated
  access (out-of-range pages return an empty array).

## Tests

`forge test` — suite creation and wiring, per-creator records, ERC-20
transfer/approve/allowance, NFT mint access control + tokenURI,
validation reverts, marketplace list/buy/cancel with exact fee
accounting and withdrawals, and pagination.

## Deploy (manual)

1. Copy `.env.example` to `.env` and fill in `PRIVATE_KEY` and
   `RPC_URL` (`.env` is git-ignored; never commit it).
2. `forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast`
3. Call `createSuite(tokenName, tokenSymbol, initialSupply, nftName,
   nftSymbol)` on the deployed factory for each suite.

Note: `lib/openzeppelin-contracts` ERC721 requires Solidity ^0.8.31, so
`foundry.toml` pins `solc_version = "0.8.31"`; the first build may need
to download that compiler. The factory embeds the creation code of all
three suite contracts, so keep the optimizer on (already set in
`foundry.toml`) to stay comfortably under the contract-size limit.

## Remaining manual steps

- Run `forge test` locally (including a contract-size check, e.g.
  `forge build --sizes`) and fix anything environment-specific.
- Deploy only when ready (nothing has been deployed), then verify on a
  block explorer if required.
