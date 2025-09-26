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
        GENERAL_USER,    // Lender, Borrower, Liquidator
        LEGAL_OFFICIAL,  // Legal Agent
        RWA_AGENT       // Real Estate Agent
    }

    struct Agent {
        AgentRole role;           // Current role
        AgentRole requestedRole;  // Role they're requesting to be upgraded to
        int256 reputationScore;
        bool isAgent;
        bool isPendingApproval;   // Whether they're waiting for admin approval
        bytes32 proofHash;        // Hash of submitted legal documents
        uint256 registeredAt;     // Timestamp of registration
    }

    mapping(address => Agent) public agents;
    
    // Access control roles
    bytes32 public constant REPUTATION_MANAGER_ROLE = keccak256("REPUTATION_MANAGER_ROLE");
    bytes32 public constant KYC_VERIFIER_ROLE = keccak256("KYC_VERIFIER_ROLE");
    bytes32 public constant AGENT_APPROVAL_ROLE = keccak256("AGENT_APPROVAL_ROLE");

    /*///////////////////////////////////////////////////////////////
                            EVENTS
    //////////////////////////////////////////////////////////////*/

    event KYCStatusUpdated(address indexed user, bool isVerified);
    event AgentRegistered(address indexed agentAddress, AgentRole role);
    event AgentRoleRequested(address indexed agentAddress, AgentRole requestedRole, bytes32 proofHash);
    event AgentRoleApproved(address indexed agentAddress, AgentRole role);
    event ReputationScoreUpdated(address indexed agentAddress, int256 newScore);

    /*///////////////////////////////////////////////////////////////
                            CONSTRUCTOR
    //////////////////////////////////////////////////////////////*/

    constructor() {
        _grantRole(DEFAULT_ADMIN_ROLE, msg.sender);
        _grantRole(REPUTATION_MANAGER_ROLE, msg.sender);
        _grantRole(KYC_VERIFIER_ROLE, msg.sender);
        _grantRole(AGENT_APPROVAL_ROLE, msg.sender);
    }
    
    /*///////////////////////////////////////////////////////////////
                          AGENT MANAGEMENT
    //////////////////////////////////////////////////////////////*/

    function registerAgent(
        address agentAddress, 
        AgentRole requestedRole,
        bytes32 proofHash
    ) external {
        require(!agents[agentAddress].isAgent, "Agent already registered");

        // All users start as GENERAL_USER
        AgentRole initialRole = AgentRole.GENERAL_USER;
        bool needsApproval = requestedRole != AgentRole.GENERAL_USER;

        agents[agentAddress] = Agent({
            role: initialRole,
            requestedRole: requestedRole,
            reputationScore: 0,
            isAgent: true,
            isPendingApproval: needsApproval,
            proofHash: proofHash,
            registeredAt: block.timestamp
        });

        emit AgentRegistered(agentAddress, initialRole);
        
        if (needsApproval) {
            emit AgentRoleRequested(agentAddress, requestedRole, proofHash);
        }
    }

    function approveAgentRole(address agentAddress) external onlyRole(AGENT_APPROVAL_ROLE) {
        Agent storage agent = agents[agentAddress];
        require(agent.isAgent, "Agent not registered");
        require(agent.isPendingApproval, "No pending approval");
        require(
            agent.requestedRole == AgentRole.LEGAL_OFFICIAL || 
            agent.requestedRole == AgentRole.RWA_AGENT, 
            "Invalid requested role"
        );

        agent.role = agent.requestedRole;
        agent.isPendingApproval = false;

        emit AgentRoleApproved(agentAddress, agent.role);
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

    function updateReputationScore(address agentAddress, int256 scoreChange) external onlyRole(REPUTATION_MANAGER_ROLE) {
        require(agents[agentAddress].isAgent, "Not an agent");
        agents[agentAddress].reputationScore += scoreChange;
        emit ReputationScoreUpdated(agentAddress, agents[agentAddress].reputationScore);
    }
    
    function getReputationScore(address agentAddress) external view returns (int256) {
        require(agents[agentAddress].isAgent, "Not an agent");
        return agents[agentAddress].reputationScore;
    }
    
    function getAgentRole(address agentAddress) external view returns (AgentRole) {
        require(agents[agentAddress].isAgent, "Not an agent");
        return agents[agentAddress].role;
    }
    
    function isAgent(address _agent) external view returns (bool) {
        return agents[_agent].isAgent;
    }
}