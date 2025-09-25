// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";
import {RwaNFT} from "./RwaNFT.sol";

interface IIdentityAndReputation {
    function getReputationScore(address user) external view returns (uint256);
    function updateReputationScore(address user, int256 change) external;
}

/**
 * @title CollateralOracle
 * @dev Manages the voting-based valuation of RWA NFTs.
 */
contract CollateralOracle is Ownable, ReentrancyGuard {
    
    // Addresses for other protocol contracts.
    address public immutable identityAndReputationAddress;
    address public immutable userRegistryAddress;
    address public immutable rwaNftAddress;

    // A struct to manage a single valuation proposal.
    struct ValuationProposal {
        address proposer;
        uint256 value;
        uint256 votesFor;
        uint256 votesAgainst;
        uint256 totalVotes;
        mapping(address => bool) hasVoted; // Tracks which agents have voted.
        bool isFinalized;
    }

    // Stores one active proposal per RwaNFT ID.
    mapping(uint256 => ValuationProposal) public currentProposals;

    // Stores the final, official valuation for each RwaNFT.
    mapping(uint256 => uint256) public officialValuation;

    event ValuationProposed(uint256 indexed tokenId, address indexed proposer, uint256 value);
    event VoteCast(uint256 indexed tokenId, address indexed voter, bool vote);
    event OfficialValuationUpdated(uint256 indexed tokenId, uint256 newOfficialValue, bool passed);

    constructor(
        address _identityAndReputationAddress,
        address _userRegistryAddress,
        address _rwaNftAddress,
        address initialOwner
    ) Ownable(initialOwner) {
        identityAndReputationAddress = _identityAndReputationAddress;
        userRegistryAddress = _userRegistryAddress;
        rwaNftAddress = _rwaNftAddress;
    }

    /**
     * @notice Allows a verified RWA Agent to propose a valuation for an RWA NFT.
     * @dev Only one proposal can be active for an NFT at a time.
     * @param _tokenId The ID of the RwaNFT.
     * @param _value The proposed valuation.
     */
    function proposeValuation(uint256 _tokenId, uint256 _value) external nonReentrant {
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        
        require(userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.RWA_AGENT), "Caller is not a verified RWA Agent");
        require(currentProposals[_tokenId].proposer == address(0) || currentProposals[_tokenId].isFinalized, "An active proposal already exists");

        // The corrected way to initialize a struct containing a mapping.
        // We get a pointer to the storage location and then assign fields individually.
        ValuationProposal storage proposal = currentProposals[_tokenId];
        proposal.proposer = msg.sender;
        proposal.value = _value;
        proposal.votesFor = 0;
        proposal.votesAgainst = 0;
        proposal.totalVotes = 0;
        proposal.isFinalized = false;

        // Note: the `hasVoted` mapping is initialized with default values (false) and doesn't need to be assigned.

        emit ValuationProposed(_tokenId, msg.sender, _value);
    }
    
    /**
     * @notice Allows a verified RWA Agent to vote on a valuation proposal.
     * @param _tokenId The ID of the RwaNFT with the active proposal.
     * @param _vote `true` for 'yes', `false` for 'no'.
     */
    function voteOnValuation(uint256 _tokenId, bool _vote) external nonReentrant {
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        ValuationProposal storage proposal = currentProposals[_tokenId];
        
        require(userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.RWA_AGENT), "Caller is not a verified RWA Agent");
        require(proposal.proposer != address(0), "No active proposal to vote on");
        require(msg.sender != proposal.proposer, "Proposer cannot vote");
        require(!proposal.isFinalized, "Proposal is already finalized");
        require(!proposal.hasVoted[msg.sender], "Agent has already voted on this proposal");

        proposal.hasVoted[msg.sender] = true;
        
        if (_vote) {
            proposal.votesFor++;
        } else {
            proposal.votesAgainst++;
        }
        proposal.totalVotes++;

        emit VoteCast(_tokenId, msg.sender, _vote);
    }

    /**
     * @notice Finalizes the valuation based on the voting outcome.
     * @dev The owner or the original proposer can call this.
     * @param _tokenId The ID of the RwaNFT.
     * @param _minVoteThreshold A simple percentage threshold for passing the vote (e.g., 75 for 75%).
     * @param _minQuorum The minimum number of votes required to finalize.
     */
    function finalizeValuation(uint256 _tokenId, uint256 _minVoteThreshold, uint256 _minQuorum) external nonReentrant {
        ValuationProposal storage proposal = currentProposals[_tokenId];
        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        
        require(!proposal.isFinalized, "Proposal is already finalized");
        require(proposal.totalVotes >= _minQuorum, "Quorum not met");
        
        bool votePassed = (proposal.votesFor * 100) / proposal.totalVotes >= _minVoteThreshold;

        if (votePassed) {
            officialValuation[_tokenId] = proposal.value;
            identityAndReputation.updateReputationScore(proposal.proposer, 10);
        } else {
            identityAndReputation.updateReputationScore(proposal.proposer, -5);
        }
        
        proposal.isFinalized = true;

        emit OfficialValuationUpdated(_tokenId, officialValuation[_tokenId], votePassed);
        
        // Clearing the proposal by resetting the proposer's address allows a new proposal.
        proposal.proposer = address(0);
    }

    /**
     * @notice Calculates the loan health factor for a given RWA NFT.
     */
    function getHealthFactor(uint256 _tokenId, uint256 _loanAmount) external view returns (uint256) {
        uint256 value = officialValuation[_tokenId];
        require(value > 0, "Official valuation not set");
        
        uint256 liquidationThreshold = 50;
        uint256 healthFactor = (value * liquidationThreshold) / _loanAmount;
        return healthFactor;
    }
}