// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {TokenNFTFactory} from "../src/TokenNFTFactory.sol";

/// @notice Deploys the factory. Configuration comes from .env
///         (see .env.example). Run manually, e.g.:
///         forge script script/Deploy.s.sol --rpc-url $RPC_URL --broadcast
///         Suites are then created by calling createSuite(...) on it.
contract Deploy is Script {
    function run() external returns (TokenNFTFactory factory) {
        uint256 deployerKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerKey);
        factory = new TokenNFTFactory();
        vm.stopBroadcast();
        console.log("TokenNFTFactory:", address(factory));
    }
}
