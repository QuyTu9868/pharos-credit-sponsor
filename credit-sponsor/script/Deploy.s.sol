// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Script, console} from "forge-std/Script.sol";
import {CreditSponsor} from "../src/CreditSponsor.sol";

/// forge script script/Deploy.s.sol --rpc-url $PHAROS_RPC_URL --private-key $PRIVATE_KEY_DEPLOYER --broadcast
contract Deploy is Script {
    address constant REGISTRY = 0x6971878D08a820dCd2ac83a879752788aDE4F6C5;
    address constant REFERENCE_APP = 0x8C8bd92385A2945b1C9Dc3e6E33b4b24E09c0983;

    function run() external {
        uint256 unit = 200_000 * 2 gwei; // one max-size tx at the 2 gwei cap
        vm.startBroadcast();
        CreditSponsor s = new CreditSponsor(REGISTRY, 200_000, 3 * unit, unit, 10 * unit, 1 days);
        s.setTarget(REFERENCE_APP, true);
        vm.stopBroadcast();
        console.log("CreditSponsor", address(s));
    }
}
