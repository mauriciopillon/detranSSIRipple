// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Script Foundry que faz o deploy do DetranVerifier e liga a porta no
IBCHandler
*/
import "forge-std/Script.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {IIBCModuleInitializer} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {DetranVerifier} from "../src/DetranVerifier.sol";

contract DeployDetranVerifier is Script {
    // run faz o deploy e chama bindPort(porta, app). Devolve o endereco do app.
    function run(
        address ibcHandlerAddr,
        address credDefRegistry,
        address didResolver,
        string calldata didDetran,
        string calldata porta
    ) external returns (address app) {
        vm.startBroadcast();
        DetranVerifier v = new DetranVerifier(ibcHandlerAddr, credDefRegistry, didResolver, didDetran);
        IIBCHandler(ibcHandlerAddr).bindPort(porta, IIBCModuleInitializer(address(v)));
        vm.stopBroadcast();
        app = address(v);
    }
}
