// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console} from "forge-std/Script.sol";
import {EscrowPay} from "../src/EscrowPay.sol";
import {MockUSD8} from "../src/MockUSD8.sol";

/// @notice Local-only deploy: MockUSD8 + EscrowPay on an anvil chain.
///         Usage: anvil --hardfork shanghai (port 8545), then
///           forge script contracts/script/DeployLocal.s.sol --rpc-url http://127.0.0.1:8545 \
///             --private-key <anvil's default account-0 key, printed at startup> --broadcast
///         (Test key only — never a real-money key.)
contract DeployLocal is Script {
    function run() external returns (MockUSD8 token, EscrowPay escrow) {
        vm.startBroadcast();
        token = new MockUSD8();
        escrow = new EscrowPay(address(token));
        vm.stopBroadcast();
        console.log("MockUSD8 deployed at:", address(token));
        console.log("EscrowPay deployed at:", address(escrow));
    }
}
