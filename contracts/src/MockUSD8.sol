// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";

/// @notice TEST-ONLY mock of tUSD8: 6 decimals, EIP-2612 permit, free mint.
///         Never deployed on Aevum testnet — the real tUSD8 is already there
///         at 0x456569838f1d43009A91ebA4263147Afd7233483.
contract MockUSD8 is ERC20, ERC20Permit {
    constructor() ERC20("Mock tUSD8", "tUSD8") ERC20Permit("Mock tUSD8") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    function mint(address to, uint256 amount) external {
        _mint(to, amount);
    }
}
