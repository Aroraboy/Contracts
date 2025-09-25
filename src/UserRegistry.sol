// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol"; 
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol"; 
import {IIdentityAndReputation} from "./IIdentityAndReputation.sol"; // Add this line
import {IdentityAndReputation} from "./IdentityAndReputation.sol";

contract UserRegistry is Pausable, Ownable, ReentrancyGuard {

    IIdentityAndReputation public immutable identityAndReputation;

    mapping(address => bool) public isUser;
    
    event UserRegistered(address indexed user);
    event AgentRegistered(address indexed agent, IdentityAndReputation.AgentRole role);

    constructor(address _identityAndReputationAddress, address initialOwner) Ownable(initialOwner) {
        identityAndReputation = IIdentityAndReputation(_identityAndReputationAddress);
    }

    function registerUser() external nonReentrant {
        require(!isUser[msg.sender], "User already registered");
        require(identityAndReputation.isKYCVerified(msg.sender), "User not KYC verified");
        
        isUser[msg.sender] = true;
        
        emit UserRegistered(msg.sender);
    }
    
    function isRegistered(address _user) external view returns (bool) {
        return isUser[_user];
    }
    
    function isVerifiedAgent(address _agent, IdentityAndReputation.AgentRole _role) external view returns (bool) {
        return identityAndReputation.isAgent(_agent) && identityAndReputation.getAgentRole(_agent) == _role;
    }
}