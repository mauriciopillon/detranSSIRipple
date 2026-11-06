// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Script Foundry que faz o deploy do DetranEmissor e liga a porta no
IBCHandler
*/
import "forge-std/Script.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {IIBCModuleInitializer} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {DetranEmissor} from "../src/DetranEmissor.sol";

contract DeployDetranEmissor is Script {
    // run faz o deploy e chama bindPort(porta, app). Devolve o endereco do app.
    function run(
        address ibcHandlerAddr,
        address credDefRegistry,
        address didResolver,
        string calldata didDetran,
        string calldata porta,
        string calldata portaFabric,
        address emissor
    ) external returns (address app) {
        vm.startBroadcast();
        DetranEmissor e = new DetranEmissor(ibcHandlerAddr, credDefRegistry, didResolver, didDetran, portaFabric, emissor);
        IIBCHandler(ibcHandlerAddr).bindPort(porta, IIBCModuleInitializer(address(e)));
        vm.stopBroadcast();
        app = address(e);
    }
}
