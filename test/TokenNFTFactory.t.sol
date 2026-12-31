// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {
    TokenNFTFactory,
    FactoryERC20,
    FactoryNFT,
    FactoryMarketplace
} from "../src/TokenNFTFactory.sol";

contract TokenNFTFactoryTest is Test {
    TokenNFTFactory factory;
    address creator = makeAddr("creator");
    address seller = makeAddr("seller");
    address buyer = makeAddr("buyer");
    address stranger = makeAddr("stranger");

    function setUp() public {
        factory = new TokenNFTFactory();
    }

    function _createSuite()
        internal
        returns (FactoryERC20 token, FactoryNFT nft, FactoryMarketplace market)
    {
        vm.prank(creator);
        (address t, address n, address m) =
            factory.createSuite("Demo Token", "DMT", 1000 ether, "Demo NFT", "DNFT");
        token = FactoryERC20(t);
        nft = FactoryNFT(n);
        market = FactoryMarketplace(m);
    }

    function testCreatesThreeContractsAndRecordsCreator() public {
        vm.prank(creator);
        (address token, address nft, address market) =
            factory.createSuite("Demo Token", "DMT", 1000 ether, "Demo NFT", "DNFT");
        assertTrue(token.code.length > 0);
        assertTrue(nft.code.length > 0);
        assertTrue(market.code.length > 0);
        assertEq(FactoryERC20(token).balanceOf(creator), 1000 ether);
        // Marketplace is wired to this suite's token and NFT.
        assertEq(address(FactoryMarketplace(market).paymentToken()), token);
        assertEq(address(FactoryMarketplace(market).nftCollection()), nft);
        TokenNFTFactory.Deployment[] memory records = factory.getDeployments(creator);
        assertEq(records.length, 1);
        assertEq(records[0].token, token);
        assertEq(records[0].nft, nft);
        assertEq(records[0].marketplace, market);
    }

    function testCreatorsHaveSeparateDeploymentRecords() public {
        vm.prank(address(1));
        factory.createSuite("A", "A", 1, "A NFT", "AN");
        vm.prank(address(2));
        factory.createSuite("B", "B", 2, "B NFT", "BN");
        assertEq(factory.getDeployments(address(1)).length, 1);
        assertEq(factory.getDeployments(address(2)).length, 1);
    }

    // ------------------------------------------------------------ ERC-20

    function testErc20TransferApproveAndAllowance() public {
        (FactoryERC20 token,,) = _createSuite();
        assertEq(token.name(), "Demo Token");
        assertEq(token.symbol(), "DMT");
        assertEq(token.decimals(), 18);
        assertEq(token.totalSupply(), 1000 ether);

        vm.prank(creator);
        token.transfer(buyer, 100 ether);
        assertEq(token.balanceOf(buyer), 100 ether);

        vm.prank(buyer);
        token.approve(stranger, 40 ether);
        assertEq(token.allowance(buyer, stranger), 40 ether);
        vm.prank(stranger);
        token.transferFrom(buyer, seller, 15 ether);
        assertEq(token.balanceOf(seller), 15 ether);
        assertEq(token.allowance(buyer, stranger), 25 ether);
    }

    function testErc20ZeroRecipientReverts() public {
        vm.expectRevert(FactoryERC20.ZeroRecipient.selector);
        new FactoryERC20("T", "T", 100, address(0));
    }

    // ------------------------------------------------------------- ERC-721

    function testNftMintOnlyBySuiteOwnerWithUri() public {
        (, FactoryNFT nft,) = _createSuite();
        assertEq(nft.owner(), creator);

        vm.prank(stranger);
        vm.expectRevert(); // OwnableUnauthorizedAccount
        nft.mint(stranger);

        vm.prank(creator);
        uint256 id = nft.mint(seller, "ipfs://example/1");
        assertEq(id, 1);
        assertEq(nft.ownerOf(id), seller);
        assertEq(nft.balanceOf(seller), 1);
        assertEq(nft.tokenURI(id), "ipfs://example/1");
        assertTrue(nft.supportsInterface(0x80ac58cd)); // ERC-721

        vm.prank(seller);
        nft.transferFrom(seller, buyer, id);
        assertEq(nft.ownerOf(id), buyer);
    }

    // ---------------------------------------------------------- validation

    function testCreateSuiteValidationReverts() public {
        vm.startPrank(creator);
        vm.expectRevert(TokenNFTFactory.EmptyTokenName.selector);
        factory.createSuite("", "DMT", 100, "Demo NFT", "DNFT");
        vm.expectRevert(TokenNFTFactory.EmptyTokenSymbol.selector);
        factory.createSuite("Demo Token", "", 100, "Demo NFT", "DNFT");
        vm.expectRevert(TokenNFTFactory.EmptyNftName.selector);
        factory.createSuite("Demo Token", "DMT", 100, "", "DNFT");
        vm.expectRevert(TokenNFTFactory.EmptyNftSymbol.selector);
        factory.createSuite("Demo Token", "DMT", 100, "Demo NFT", "");
        vm.expectRevert(TokenNFTFactory.ZeroSupply.selector);
        factory.createSuite("Demo Token", "DMT", 0, "Demo NFT", "DNFT");
        vm.stopPrank();
        assertEq(factory.deploymentCount(creator), 0);
    }

    // --------------------------------------------------------- marketplace

    function testMarketplaceListBuyAndWithdraw() public {
        (FactoryERC20 token, FactoryNFT nft, FactoryMarketplace market) = _createSuite();
        vm.prank(creator);
        uint256 id = nft.mint(seller);
        vm.prank(creator);
        token.transfer(buyer, 100 ether);

        vm.startPrank(seller);
        nft.approve(address(market), id);
        market.list(id, 100 ether);
        vm.stopPrank();

        vm.startPrank(buyer);
        token.approve(address(market), 100 ether);
        market.buy(id);
        vm.stopPrank();

        assertEq(nft.ownerOf(id), buyer);
        // Default fee 250 bps = 2.5 ether to the suite owner (creator).
        assertEq(market.proceeds(seller), 97.5 ether);
        assertEq(market.proceeds(creator), 2.5 ether);

        vm.prank(seller);
        market.withdrawProceeds();
        assertEq(token.balanceOf(seller), 97.5 ether);
        vm.prank(creator);
        market.withdrawProceeds();
        assertEq(token.balanceOf(address(market)), 0);
    }

    function testMarketplaceCancelAndGuards() public {
        (, FactoryNFT nft, FactoryMarketplace market) = _createSuite();
        vm.prank(creator);
        uint256 id = nft.mint(seller);

        vm.startPrank(seller);
        vm.expectRevert(FactoryMarketplace.ZeroPrice.selector);
        market.list(id, 0);
        nft.approve(address(market), id);
        market.list(id, 10 ether);
        vm.stopPrank();

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(FactoryMarketplace.NotSeller.selector, stranger, id)
        );
        market.cancelListing(id);

        vm.prank(seller);
        market.cancelListing(id);
        assertFalse(market.getListing(id).active);

        vm.prank(buyer);
        vm.expectRevert(abi.encodeWithSelector(FactoryMarketplace.NotListed.selector, id));
        market.buy(id);
    }

    // ----------------------------------------------------------- pagination

    function testGetDeploymentsPaginated() public {
        address[] memory tokens = new address[](3);
        vm.startPrank(creator);
        for (uint256 i = 0; i < 3; i++) {
            (address t,,) = factory.createSuite("T", "T", 1, "N", "N");
            tokens[i] = t;
        }
        vm.stopPrank();

        assertEq(factory.deploymentCount(creator), 3);
        TokenNFTFactory.Deployment[] memory page1 =
            factory.getDeploymentsPaginated(creator, 0, 2);
        assertEq(page1.length, 2);
        assertEq(page1[0].token, tokens[0]);
        assertEq(page1[1].token, tokens[1]);

        TokenNFTFactory.Deployment[] memory page2 =
            factory.getDeploymentsPaginated(creator, 2, 2);
        assertEq(page2.length, 1);
        assertEq(page2[0].token, tokens[2]);

        assertEq(factory.getDeploymentsPaginated(creator, 3, 2).length, 0);
        assertEq(factory.getDeploymentsPaginated(creator, 0, 0).length, 0);
        assertEq(factory.getDeploymentsPaginated(stranger, 0, 10).length, 0);
    }
}
