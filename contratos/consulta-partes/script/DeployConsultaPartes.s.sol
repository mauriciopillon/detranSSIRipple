// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Script Foundry que faz o deploy do ConsultaPartesTeste e liga a porta no
IBCHandler (bindPort e onlyOwner: roda com a conta dona do handler).
*/
import "forge-std/Script.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {IIBCModuleInitializer} from "yui-ibc-solidity/core/26-router/IIBCModule.sol";
import {ConsultaPartesTeste} from "../src/ConsultaPartesTeste.sol";

contract DeployConsultaPartes is Script {
    // run faz o deploy e chama bindPort(porta, app). Devolve o endereco do app.
    function run(address ibcHandlerAddr, string calldata porta) external returns (address app) {
        vm.startBroadcast();
        ConsultaPartesTeste c = new ConsultaPartesTeste(ibcHandlerAddr);
        IIBCHandler(ibcHandlerAddr).bindPort(porta, IIBCModuleInitializer(address(c)));
        vm.stopBroadcast();
        app = address(c);
    }
}
