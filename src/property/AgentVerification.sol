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

    mapping(IdentityAndReputation.AgentRole => bytes32) private roleConfigIds;
    
    event AgentVerificationInitiated(
        address indexed user,
        IdentityAndReputation.AgentRole role
    );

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

    /**
     * @notice Initiates the verification process for a user/agent
     * @param requestedRole The role being requested
     * @param proofHash Hash of supporting documents (for specialized agent roles)
     */
    function initiateVerification(
        IdentityAndReputation.AgentRole requestedRole,
        bytes32 proofHash
    ) external {
        if (requestedRole != IdentityAndReputation.AgentRole.GENERAL_USER) {
            require(proofHash != bytes32(0), "Proof hash required for specialized roles");
        }

        emit AgentVerificationInitiated(msg.sender, requestedRole);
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
        IdentityAndReputation.AgentRole role = IdentityAndReputation.AgentRole(roleAsUint8);
        return roleConfigIds[role];
    }

    function customVerificationHook(
        ISelfVerificationRoot.GenericDiscloseOutputV2 memory output,
        bytes memory userData
    ) internal override {
        (uint8 roleAsUint8, bytes32 proofHash) = abi.decode(userData, (uint8, bytes32));
        IdentityAndReputation.AgentRole requestedRole = IdentityAndReputation.AgentRole(roleAsUint8);
        address userAddress = address(uint160(output.userIdentifier));

        // Set KYC status to verified
        identityAndReputation.setKYCStatus(userAddress, true);
        
        // Register the agent (they'll start as GENERAL_USER if requesting specialized role)
        identityAndReputation.registerAgent(userAddress, requestedRole, proofHash);
        
        emit AgentVerificationCompleted(userAddress, requestedRole, proofHash);
    }

    function isVerifiedAgent(address user, IdentityAndReputation.AgentRole role) external view returns (bool) {
        return identityAndReputation.isKYCVerified(user) && 
               identityAndReputation.getAgentRole(user) == role;
    }
}