// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol"; 
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

/**
 * @title UserRegistry
 * @dev Manages user registrations and reputation scores for the gems protocol
 */
contract UserRegistry is Pausable, Ownable, ReentrancyGuard {

    // User data structure
    struct User {
        bool isRegistered;
        uint256 reputationScore;
        uint256 registeredAt;
    }

    // User mappings
    mapping(address => User) public users;
    
    // Events
    event UserRegistered(address indexed user, uint256 initialReputationScore);
    event ReputationUpdated(address indexed user, uint256 newScore);

    constructor(address initialOwner) Ownable(initialOwner) {}

    /**
     * @notice Register a new user in the protocol
     */
    function registerUser() external nonReentrant whenNotPaused {
        require(!users[msg.sender].isRegistered, "User already registered");
        
        // Register with initial reputation score of 100
        users[msg.sender] = User({
            isRegistered: true,
            reputationScore: 100,
            registeredAt: block.timestamp
        });
        
        emit UserRegistered(msg.sender, 100);
    }
    
    /**
     * @notice Check if a user is registered
     * @param _user Address of the user to check
     */
    function isRegistered(address _user) external view returns (bool) {
        return users[_user].isRegistered;
    }
    
    /**
     * @notice Get a user's reputation score
     * @param _user Address of the user
     */
    function getReputationScore(address _user) external view returns (uint256) {
        require(users[_user].isRegistered, "User not registered");
        return users[_user].reputationScore;
    }
    
    /**
     * @notice Update a user's reputation score
     * @param _user Address of the user
     * @param _change The change to apply to the reputation (can be positive or negative)
     */
    function updateReputationScore(address _user, int256 _change) external onlyOwner {
        require(users[_user].isRegistered, "User not registered");
        
        User storage user = users[_user];
        
        if (_change >= 0) {
            user.reputationScore += uint256(_change);
        } else {
            // Ensure we don't underflow
            uint256 absChange = uint256(-_change);
            if (user.reputationScore <= absChange) {
                user.reputationScore = 0;
            } else {
                user.reputationScore -= absChange;
            }
        }
        
        emit ReputationUpdated(_user, user.reputationScore);
    }

    /**
     * @notice Pause the contract
     */
    function pause() external onlyOwner {
        _pause();
    }

    /**
     * @notice Unpause the contract
     */
    function unpause() external onlyOwner {
        _unpause();
    }
}
