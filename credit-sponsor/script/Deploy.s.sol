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
        CreditSponsor s = new CreditSponsor(REGISTRY, 200_000, 3 * unit, unit, 10 * unit, 1);
        s.setTarget(REFERENCE_APP, true);
        s.setRegistryMaxGasPrice(2 gwei); // before locking: the cap sets the water level
        s.enroll(0x5ef514219D6738e34D7148A083Da88DaaBeFfe28, true); // challenge wallet A
        s.enroll(0x2080a9DFD57c2b4352b5C14D4a724D019E5931EF, true); // challenge wallet B
        vm.stopBroadcast();
        console.log("CreditSponsor", address(s));
    }
}
