// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {SelfVerificationRoot} from "@selfxyz/contracts/contracts/abstract/SelfVerificationRoot.sol";
import {ISelfVerificationRoot} from "@selfxyz/contracts/contracts/interfaces/ISelfVerificationRoot.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {IIdentityVerificationHubV2} from "@selfxyz/contracts/contracts/interfaces/IIdentityVerificationHubV2.sol";
import {IIdentityAndReputation} from "./IIdentityAndReputation.sol"; // Keep this line.
import {IdentityAndReputation} from "./IdentityAndReputation.sol";

contract AgentVerification is SelfVerificationRoot, Ownable {
    
    IIdentityVerificationHubV2 private verificationHub;
    IIdentityAndReputation public immutable identityAndReputation;

    mapping(address => IdentityAndReputation.Agent) public agentProfiles;
    
    mapping(IdentityAndReputation.AgentRole => bytes32) private roleConfigIds;

    event AgentVerificationCompleted(
        address indexed user,
        IdentityAndReputation.AgentRole role,
        bytes32 proofHash
    );

    constructor(
        address _identityVerificationHubV2Address,
        address _identityAndReputationAddress,
        uint256 _scope,
        address initialOwner
    ) SelfVerificationRoot(_identityVerificationHubV2Address, _scope) Ownable(initialOwner) {
        verificationHub = IIdentityVerificationHubV2(_identityVerificationHubV2Address);
        identityAndReputation = IIdentityAndReputation(_identityAndReputationAddress);
    }
    
    function setConfigId(IdentityAndReputation.AgentRole role, bytes32 configId) external onlyOwner {
        roleConfigIds[role] = configId;
    }

    function submitProof(
        bytes memory proof,
        bytes memory input,
        bytes memory userData
    ) external {
        bytes memory baseVerificationInput = abi.encodePacked(proof, input);
        
        verificationHub.verify(baseVerificationInput, userData);
    }

    function getConfigId(
        bytes32 destinationChainId,
        bytes32 userIdentifier,
        bytes memory userDefinedData
    ) public view override returns (bytes32) {
        (uint8 roleAsUint8, ) = abi.decode(userDefinedData, (uint8, bytes32));
        return roleConfigIds[IdentityAndReputation.AgentRole(roleAsUint8)];
    }

    function customVerificationHook(
        ISelfVerificationRoot.GenericDiscloseOutputV2 memory output,
        bytes memory userData
    ) internal override {
        (uint8 roleAsUint8, bytes32 proofHash) = abi.decode(userData, (uint8, bytes32));
        IdentityAndReputation.AgentRole intendedRole = IdentityAndReputation.AgentRole(roleAsUint8);
        address userAddress = address(uint160(output.userIdentifier));

        identityAndReputation.setKYCStatus(userAddress, true);
        
        emit AgentVerificationCompleted(userAddress, intendedRole, proofHash);
    }

    function isVerifiedAgent(address user, IdentityAndReputation.AgentRole role) external view returns (bool) {
        IdentityAndReputation.Agent memory profile = identityAndReputation.agents(user);
        return identityAndReputation.isKYCVerified(user) && profile.role == role;
    }
}