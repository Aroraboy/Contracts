// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IdentityAndReputation} from "./IdentityAndReputation.sol";

interface IIdentityAndReputation {
    function updateReputationScore(address user, int256 change) external;
    function setKYCStatus(address user, bool isVerified) external;
    function getAgentRole(address user) external view returns (IdentityAndReputation.AgentRole);
    function isAgent(address user) external view returns (bool);
    function isKYCVerified(address user) external view returns (bool); // Added this function
    
    // This is the new getter function for the agents mapping.
    function agents(address) external view returns (IdentityAndReputation.Agent memory);
}