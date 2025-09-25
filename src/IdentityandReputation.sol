// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title IdentityAndReputation
 * @dev This contract manages user identity verification and reputation scores for platform agents.
 * It's designed to be the central hub for on-chain identity and trust.
 */
contract IdentityAndReputation is AccessControl, Pausable, ReentrancyGuard {
    
    /*///////////////////////////////////////////////////////////////
                            STATE VARIABLES
    //////////////////////////////////////////////////////////////*/

    // --- Identity Layer ---
    mapping(address => bool) private _isKYCVerified;

    // --- Reputation Layer ---
    enum AgentRole {
        RWA_AGENT,
        LEGAL_OFFICIAL,
        SALES_AGENT,
        GENERAL_USER
    }

    struct Agent {
        AgentRole role;
        int256 reputationScore; // Changed to int256 to handle negative scores.
        bool isAgent;
    }

    mapping(address => Agent) public agents;
    
    bytes32 public constant REPUTATION_MANAGER_ROLE = keccak256("REPUTATION_MANAGER_ROLE");
    bytes32 public constant KYC_VERIFIER_ROLE = keccak256("KYC_VERIFIER_ROLE"); // New role for AgentVerification contract.

    /*///////////////////////////////////////////////////////////////
                            CONSTRUCTOR & INITIALIZER
    //////////////////////////////////////////////////////////////*/

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(REPUTATION_MANAGER_ROLE, msg.sender);
        _grantRole(KYC_VERIFIER_ROLE, msg.sender);
    }
    
    /*///////////////////////////////////////////////////////////////
                          IDENTITY MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    function setKYCStatus(address user, bool isVerified) external onlyRole(KYC_VERIFIER_ROLE) {
        _isKYCVerified[user] = isVerified;
        emit KYCStatusUpdated(user, isVerified);
    }

    function isKYCVerified(address user) external view returns (bool) {
        return _isKYCVerified[user];
    }
    
    /*///////////////////////////////////////////////////////////////
                          REPUTATION SYSTEM
    //////////////////////////////////////////////////////////////*/

    function registerAgent(address agentAddress, AgentRole role) external onlyRole(REPUTATION_MANAGER_ROLE) {
        require(!agents[agentAddress].isAgent, "IdentityAndReputation: Agent already registered");
        agents[agentAddress] = Agent({
            role: role,
            reputationScore: 0,
            isAgent: true
        });
        emit AgentRegistered(agentAddress, role);
    }

    function updateReputationScore(address agentAddress, int256 scoreChange) external onlyRole(REPUTATION_MANAGER_ROLE) {
        require(agents[agentAddress].isAgent, "IdentityAndReputation: Agent not registered");
        
        int256 currentScore = agents[agentAddress].reputationScore;
        
        // Prevent score from dropping below zero.
        if (scoreChange < 0 && currentScore + scoreChange < 0) {
            agents[agentAddress].reputationScore = 0;
        } else {
            agents[agentAddress].reputationScore += scoreChange;
        }
        
        emit ReputationScoreUpdated(agentAddress, agents[agentAddress].reputationScore);
    }
    
    function getReputationScore(address agentAddress) external view returns (int256) {
        return agents[agentAddress].reputationScore;
    }
    
    function getAgentRole(address agentAddress) external view returns (AgentRole) {
        return agents[agentAddress].role;
    }
    
    function isAgent(address _agent) external view returns (bool) {
        return agents[_agent].isAgent;
    }

    /*///////////////////////////////////////////////////////////////
                            EVENTS
    //////////////////////////////////////////////////////////////*/

    event KYCStatusUpdated(address indexed user, bool isVerified);
    event AgentRegistered(address indexed agentAddress, AgentRole role);
    event ReputationScoreUpdated(address indexed agentAddress, int256 newScore);
}