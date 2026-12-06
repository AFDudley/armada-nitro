// SPDX-License-Identifier: UNLICENSED
pragma solidity ^0.8.28;

// Not part of upstream MetaLeX-Tech/cybercorps-contracts (env/sources.lock.json's
// metalex-cybercorps-contracts pin): copied into the cloned checkout's own script/
// directory by stack/container-build/cerc-armada-nitro-env/Dockerfile's
// src-metalex-cybercorps-contracts build stage (never modifies a file upstream pins).
// See env/reconciler/modules/metalex.py for why this script exists and how it is run.
//
// Upstream's own script/deploy.s.sol is gated to five hardcoded mainnet/L2 chain IDs and a
// hardcoded stablecoin address per chain (no fixturenet support, no configurable stable).
// This script performs the same one-time protocol bootstrap (BorgAuth, the four component
// factories, the shared CyberAgreementRegistry + CertificateUriBuilder singletons,
// CyberCorpFactory) for ANY chain id, wired to a `STABLE_ADDRESS` env var instead of a
// hardcoded table, then deploys one CyberCorp via CyberCorpFactory.deployCyberCorp --
// exactly the call upstream's own PRIVATE_KEY_MAIN flow makes. Verified end-to-end
// (bootstrap + deployCyberCorp, bytecode/typehash/domain-separator checks) against a real
// local anvil chain at upstream commit 1b6f4a6f9bd9d0931f8124edd294ac3cf616dc6d while
// authoring env/reconciler/modules/metalex.py.
import {Script, console2} from "forge-std/Script.sol";
import {ERC1967Proxy} from "@openzeppelin/contracts/proxy/ERC1967/ERC1967Proxy.sol";

import {BorgAuth} from "../src/libs/auth.sol";
import {CyberAgreementRegistry} from "../src/CyberAgreementRegistry.sol";
import {CertificateUriBuilder} from "../src/CertificateUriBuilder.sol";
import {IssuanceManager} from "../src/IssuanceManager.sol";
import {IssuanceManagerFactory} from "../src/IssuanceManagerFactory.sol";
import {LedgerEntryToken} from "../src/LedgerEntryToken.sol";
import {CyberScrip} from "../src/CyberScrip.sol";
import {CyberCorp} from "../src/CyberCorp.sol";
import {CyberCorpSingleFactory} from "../src/CyberCorpSingleFactory.sol";
import {DealManagerFactory} from "../src/DealManagerFactory.sol";
import {DealManager} from "../src/DealManager.sol";
import {RoundManagerFactory} from "../src/RoundManagerFactory.sol";
import {RoundManager} from "../src/RoundManager.sol";
import {CyberCorpFactory} from "../src/CyberCorpFactory.sol";
import "../src/CyberCorpConstants.sol"; // CompanyOfficer

contract ArmadaNitroFixturenetDeploy is Script {
    function run()
        public
        returns (
            address registry,
            address roundManagerAddress,
            address dealManagerAddress,
            address cyberCorpFactoryAddress
        )
    {
        uint256 deployerPrivateKey = vm.envUint("DEPLOYER_PRIVATE_KEY");
        address stable = vm.envAddress("STABLE_ADDRESS");
        address deployerAddress = vm.addr(deployerPrivateKey);
        bytes32 salt = bytes32(keccak256("ArmadaNitroFixturenet"));

        vm.startBroadcast(deployerPrivateKey);

        BorgAuth auth = new BorgAuth(deployerAddress);

        address issuanceManagerImplementation = address(new IssuanceManager());
        address cyberCertPrinterImplementation = address(new LedgerEntryToken());
        address cyberCert20Implementation = address(new CyberScrip());
        address issuanceManagerFactory = address(
            new ERC1967Proxy(
                address(new IssuanceManagerFactory()),
                abi.encodeWithSelector(
                    IssuanceManagerFactory.initialize.selector,
                    address(auth),
                    issuanceManagerImplementation,
                    cyberCertPrinterImplementation,
                    cyberCert20Implementation
                )
            )
        );

        address cyberCorpSingleFactory = address(
            new ERC1967Proxy(
                address(new CyberCorpSingleFactory()),
                abi.encodeWithSelector(
                    CyberCorpSingleFactory.initialize.selector,
                    address(auth),
                    address(new CyberCorp())
                )
            )
        );

        address dealManagerFactory = address(
            new ERC1967Proxy(
                address(new DealManagerFactory()),
                abi.encodeWithSelector(
                    DealManagerFactory.initialize.selector,
                    address(auth),
                    address(new DealManager())
                )
            )
        );

        address roundManagerFactory = address(
            new ERC1967Proxy(
                address(new RoundManagerFactory()),
                abi.encodeWithSelector(
                    RoundManagerFactory.initialize.selector,
                    address(auth),
                    address(new RoundManager())
                )
            )
        );

        registry = address(
            new ERC1967Proxy(
                address(new CyberAgreementRegistry()),
                abi.encodeWithSelector(CyberAgreementRegistry.initialize.selector, address(auth))
            )
        );

        address uriBuilder = address(
            new ERC1967Proxy(
                address(new CertificateUriBuilder()),
                abi.encodeWithSelector(CertificateUriBuilder.initialize.selector, address(auth))
            )
        );

        CyberCorpFactory cyberCorpFactory = CyberCorpFactory(
            address(
                new ERC1967Proxy(
                    address(new CyberCorpFactory()),
                    abi.encodeWithSelector(
                        CyberCorpFactory.initialize.selector,
                        address(auth),
                        registry,
                        issuanceManagerFactory,
                        cyberCorpSingleFactory,
                        dealManagerFactory,
                        roundManagerFactory,
                        uriBuilder
                    )
                )
            )
        );
        cyberCorpFactoryAddress = address(cyberCorpFactory);
        cyberCorpFactory.setStable(stable);
        RoundManagerFactory(roundManagerFactory).setWhitelistedToken(stable, true);
        // A dedicated, real BorgAuth for lexchexAuth, with the factory itself granted
        // OWNER_ROLE on it. Upstream's CyberCorpFactory.initialize() defaults lexchexAuth to
        // a mainnet-only placeholder address (no code on a fresh fixturenet), and
        // _deployAndInitializeRoundManager then calls BorgAuth(lexchexAuth).updateRole(...)
        // as the factory unconditionally: pointing lexchexAuth at a real BorgAuth the
        // factory holds OWNER_ROLE on keeps that call from reverting.
        BorgAuth lexchexAuth = new BorgAuth(deployerAddress);
        lexchexAuth.updateRole(address(cyberCorpFactory), lexchexAuth.OWNER_ROLE());
        cyberCorpFactory.setLexchexAuth(address(lexchexAuth));

        CompanyOfficer memory officer = CompanyOfficer({
            eoa: deployerAddress,
            name: "Armada Fixturenet",
            contact: "armada-nitro@fixturenet.local",
            title: "Officer"
        });

        (, , , dealManagerAddress, roundManagerAddress) = cyberCorpFactory.deployCyberCorp(
            salt,
            "Armada Fixturenet Corp",
            "LLC",
            "Delaware",
            "armada-nitro@fixturenet.local",
            "Delaware",
            deployerAddress,
            officer
        );

        vm.stopBroadcast();

        console2.log("CyberAgreementRegistry:", registry);
        console2.log("RoundManager:", roundManagerAddress);
        console2.log("DealManager:", dealManagerAddress);
        console2.log("CyberCorpFactory:", cyberCorpFactoryAddress);
    }
}
