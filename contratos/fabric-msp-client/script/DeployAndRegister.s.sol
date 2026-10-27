// SPDX-License-Identifier: Apache-2.0
pragma solidity ^0.8.20;

/*
Script Foundry que faz o deploy do light client fabric-msp no Besu e o
registra no IBCHandler.
*/
import "forge-std/Script.sol";
import {IIBCHandler} from "yui-ibc-solidity/core/25-handler/IIBCHandler.sol";
import {ILightClient} from "yui-ibc-solidity/core/02-client/ILightClient.sol";
import {FabricMSPClient} from "../src/FabricMSPClient.sol";
import {FabricEndorsementVerifier} from "../src/FabricEndorsementVerifier.sol";

contract DeployAndRegister is Script {
    string constant CLIENT_TYPE = "fabric-msp";

    // run faz o deploy do FabricEndorsementVerifier e do FabricMSPClient e
    // chama registerClient("fabric-msp", ...) no IBCHandler. Devolve o endereço
    // do client.
    function run(address ibcHandlerAddr) external returns (address fabricMSPClientAddr) {
        vm.startBroadcast();
        FabricEndorsementVerifier verifier = new FabricEndorsementVerifier();
        FabricMSPClient client = new FabricMSPClient(ibcHandlerAddr, verifier);
        IIBCHandler(ibcHandlerAddr).registerClient(CLIENT_TYPE, ILightClient(address(client)));
        vm.stopBroadcast();

        fabricMSPClientAddr = address(client);
    }
}
