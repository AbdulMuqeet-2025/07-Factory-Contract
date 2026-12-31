// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/// @title FactoryERC20
/// @notice Real ERC-20 (OpenZeppelin) with a fixed initial supply minted to
///         the suite creator: transfer / approve / allowance / decimals all
///         behave as the standard requires.
contract FactoryERC20 is ERC20 {
    error EmptyName();
    error EmptySymbol();
    error ZeroSupply();
    error ZeroRecipient();

    constructor(string memory name_, string memory symbol_, uint256 supply, address recipient)
        ERC20(name_, symbol_)
    {
        if (bytes(name_).length == 0) revert EmptyName();
        if (bytes(symbol_).length == 0) revert EmptySymbol();
        if (supply == 0) revert ZeroSupply();
        if (recipient == address(0)) revert ZeroRecipient();
        _mint(recipient, supply);
    }
}

/// @title FactoryNFT
/// @notice Real ERC-721 (OpenZeppelin ERC721 + URIStorage). Only the suite
///         owner (the creator who called `createSuite`) can mint.
contract FactoryNFT is ERC721URIStorage, Ownable {
    error EmptyName();
    error EmptySymbol();
    error ZeroRecipient();

    /// @notice Next token id to be minted. Ids start at 1 (as before).
    uint256 public nextId = 1;

    constructor(string memory name_, string memory symbol_, address suiteOwner)
        ERC721(name_, symbol_)
        Ownable(suiteOwner)
    {
        if (bytes(name_).length == 0) revert EmptyName();
        if (bytes(symbol_).length == 0) revert EmptySymbol();
    }

    function mint(address to) external onlyOwner returns (uint256 id) {
        id = _mintNext(to);
    }

    function mint(address to, string calldata uri) external onlyOwner returns (uint256 id) {
        id = _mintNext(to);
        if (bytes(uri).length != 0) {
            _setTokenURI(id, uri);
        }
    }

    function _mintNext(address to) internal returns (uint256 id) {
        if (to == address(0)) revert ZeroRecipient();
        id = nextId++;
        _safeMint(to, id);
    }
}

/// @title FactoryMarketplace
/// @notice Working marketplace for one suite: list / cancel / buy that
///         suite's NFTs, paid in that suite's ERC-20 token. A capped
///         platform fee (basis points) goes to the suite owner; seller
///         proceeds and fees are pull-payments collected with
///         `withdrawProceeds`, so funds are never locked.
/// @dev Fee-on-transfer payment tokens are not supported: payments are
///      checked with a balance-delta and must arrive in full.
contract FactoryMarketplace is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    error ZeroAddress();
    error ZeroPrice();
    error FeeTooHigh(uint256 feeBps, uint256 maxFeeBps);
    error NotTokenOwner(address caller, uint256 tokenId);
    error MarketplaceNotApproved(uint256 tokenId);
    error AlreadyListed(uint256 tokenId);
    error NotListed(uint256 tokenId);
    error NotSeller(address caller, uint256 tokenId);
    error SellerNoLongerOwns(uint256 tokenId);
    error CannotBuyOwnListing(uint256 tokenId);
    error PaymentAmountMismatch(uint256 expected, uint256 received);
    error NothingToWithdraw(address caller);

    struct Listing {
        address seller;
        uint256 price;
        bool active;
    }

    uint256 public constant MAX_FEE_BPS = 1_000; // 10%
    uint256 private constant BPS_DENOMINATOR = 10_000;

    IERC20 public immutable paymentToken;
    FactoryNFT public immutable nftCollection;

    /// @notice Platform fee on sales, in basis points (250 = 2.5%).
    uint256 public feeBps = 250;
    mapping(uint256 tokenId => Listing) public listings;
    mapping(address account => uint256) public proceeds;

    event Listed(uint256 indexed tokenId, address indexed seller, uint256 price);
    event ListingCancelled(uint256 indexed tokenId, address indexed seller);
    event Sold(
        uint256 indexed tokenId,
        address indexed seller,
        address indexed buyer,
        uint256 price,
        uint256 fee
    );
    event ProceedsWithdrawn(address indexed account, uint256 amount);
    event FeeBpsUpdated(uint256 oldFeeBps, uint256 newFeeBps);

    constructor(address token, address nft, address suiteOwner) Ownable(suiteOwner) {
        if (token == address(0) || nft == address(0)) revert ZeroAddress();
        paymentToken = IERC20(token);
        nftCollection = FactoryNFT(nft);
    }

    function setFeeBps(uint256 newFeeBps) external onlyOwner {
        if (newFeeBps > MAX_FEE_BPS) revert FeeTooHigh(newFeeBps, MAX_FEE_BPS);
        emit FeeBpsUpdated(feeBps, newFeeBps);
        feeBps = newFeeBps;
    }

    /// @notice List an NFT you own. Non-custodial: approve this marketplace
    ///         first (`nft.approve(marketplace, tokenId)` or
    ///         `setApprovalForAll`); the NFT stays in your wallet.
    function list(uint256 tokenId, uint256 price) external {
        if (price == 0) revert ZeroPrice();
        if (nftCollection.ownerOf(tokenId) != msg.sender) {
            revert NotTokenOwner(msg.sender, tokenId);
        }
        if (listings[tokenId].active) revert AlreadyListed(tokenId);
        if (
            nftCollection.getApproved(tokenId) != address(this)
                && !nftCollection.isApprovedForAll(msg.sender, address(this))
        ) {
            revert MarketplaceNotApproved(tokenId);
        }
        listings[tokenId] = Listing({seller: msg.sender, price: price, active: true});
        emit Listed(tokenId, msg.sender, price);
    }

    function cancelListing(uint256 tokenId) external {
        Listing memory listing = listings[tokenId];
        if (!listing.active) revert NotListed(tokenId);
        if (listing.seller != msg.sender) revert NotSeller(msg.sender, tokenId);
        delete listings[tokenId];
        emit ListingCancelled(tokenId, msg.sender);
    }

    function buy(uint256 tokenId) external nonReentrant {
        Listing memory listing = listings[tokenId];
        if (!listing.active) revert NotListed(tokenId);
        if (listing.seller == msg.sender) revert CannotBuyOwnListing(tokenId);
        if (nftCollection.ownerOf(tokenId) != listing.seller) {
            revert SellerNoLongerOwns(tokenId);
        }

        // Checks-effects-interactions before external calls.
        delete listings[tokenId];
        uint256 fee = (listing.price * feeBps) / BPS_DENOMINATOR;
        proceeds[listing.seller] += listing.price - fee;
        if (fee != 0) {
            proceeds[owner()] += fee;
        }

        uint256 balanceBefore = paymentToken.balanceOf(address(this));
        paymentToken.safeTransferFrom(msg.sender, address(this), listing.price);
        uint256 received = paymentToken.balanceOf(address(this)) - balanceBefore;
        if (received != listing.price) {
            revert PaymentAmountMismatch(listing.price, received);
        }

        nftCollection.safeTransferFrom(listing.seller, msg.sender, tokenId);
        emit Sold(tokenId, listing.seller, msg.sender, listing.price, fee);
    }

    function getListing(uint256 tokenId) external view returns (Listing memory) {
        return listings[tokenId];
    }

    /// @notice Withdraw everything owed to you (seller proceeds and/or fees).
    function withdrawProceeds() external nonReentrant {
        uint256 amount = proceeds[msg.sender];
        if (amount == 0) revert NothingToWithdraw(msg.sender);
        proceeds[msg.sender] = 0;
        paymentToken.safeTransfer(msg.sender, amount);
        emit ProceedsWithdrawn(msg.sender, amount);
    }
}

/// @title TokenNFTFactory
/// @notice Deploys a complete suite (ERC-20 + ERC-721 + marketplace wired to
///         both) in one transaction and records it against the creator.
///         The creator receives the whole token supply and owns the NFT
///         collection and the marketplace (minting rights + fee income).
contract TokenNFTFactory {
    error EmptyTokenName();
    error EmptyTokenSymbol();
    error EmptyNftName();
    error EmptyNftSymbol();
    error ZeroSupply();

    struct Deployment {
        address token;
        address nft;
        address marketplace;
    }

    mapping(address => Deployment[]) private deploymentsByCreator;
    event SuiteCreated(address indexed creator, address token, address nft, address marketplace);

    function createSuite(
        string calldata tokenName,
        string calldata tokenSymbol,
        uint256 initialSupply,
        string calldata nftName,
        string calldata nftSymbol
    ) external returns (address token, address nft, address marketplace) {
        if (bytes(tokenName).length == 0) revert EmptyTokenName();
        if (bytes(tokenSymbol).length == 0) revert EmptyTokenSymbol();
        if (bytes(nftName).length == 0) revert EmptyNftName();
        if (bytes(nftSymbol).length == 0) revert EmptyNftSymbol();
        if (initialSupply == 0) revert ZeroSupply();

        FactoryERC20 t = new FactoryERC20(tokenName, tokenSymbol, initialSupply, msg.sender);
        FactoryNFT n = new FactoryNFT(nftName, nftSymbol, msg.sender);
        FactoryMarketplace m = new FactoryMarketplace(address(t), address(n), msg.sender);
        token = address(t);
        nft = address(n);
        marketplace = address(m);
        deploymentsByCreator[msg.sender].push(Deployment(token, nft, marketplace));
        emit SuiteCreated(msg.sender, token, nft, marketplace);
    }

    /// @notice All suites created by `creator` (kept for compatibility;
    ///         prefer the paginated getter for large histories).
    function getDeployments(address creator) external view returns (Deployment[] memory) {
        return deploymentsByCreator[creator];
    }

    function deploymentCount(address creator) external view returns (uint256) {
        return deploymentsByCreator[creator].length;
    }

    /// @notice One page of `creator`'s suites. An offset past the end (or a
    ///         zero limit) returns an empty array instead of reverting.
    function getDeploymentsPaginated(address creator, uint256 offset, uint256 limit)
        external
        view
        returns (Deployment[] memory page)
    {
        Deployment[] storage all = deploymentsByCreator[creator];
        if (offset >= all.length || limit == 0) {
            return new Deployment[](0);
        }
        uint256 remaining = all.length - offset;
        uint256 count = limit < remaining ? limit : remaining;
        page = new Deployment[](count);
        for (uint256 i = 0; i < count; i++) {
            page[i] = all[offset + i];
        }
    }
}
