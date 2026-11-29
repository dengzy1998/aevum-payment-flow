// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {EscrowPay} from "../src/EscrowPay.sol";

/// @notice Deploy EscrowPay to Aevum testnet (chain 44005).
///         tUSD8 on Aevum testnet: 0x456569838f1d43009A91ebA4263147Afd7233483
///         Usage (keystore, never paste a raw key):
///           cast wallet import aevum-deployer --interactive
///           forge script contracts/script/Deploy.s.sol --rpc-url https://rpc-test.qday.info \
///             --account aevum-deployer --sender <addr> --legacy --broadcast
contract Deploy is Script {
    function run() external returns (EscrowPay escrow) {
        address tusd8 = vm.envOr("TUSD8", address(0x456569838f1d43009A91ebA4263147Afd7233483));
        vm.startBroadcast();
        escrow = new EscrowPay(tusd8);
        vm.stopBroadcast();
        console.log("EscrowPay deployed at:", address(escrow));
        console.log("token (tUSD8):", tusd8);
    }
}
