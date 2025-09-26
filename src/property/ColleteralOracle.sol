// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";
import {RwaNFT} from "./RwaNFT.sol";

interface IERC721 {
    function ownerOf(uint256 tokenId) external view returns (address);
}

interface IIdentityAndReputation {
    function getAgentRole(address user) external view returns (IdentityAndReputation.AgentRole);
    function getReputationScore(address user) external view returns (uint256);
    function updateReputationScore(address user, int256 change) external;
}

/**
 * @title CollateralOracle
 * @dev Manages the voting-based valuation of RWA NFTs.
 */
contract CollateralOracle is Ownable, ReentrancyGuard {
    
    address public immutable identityAndReputationAddress;
    address public immutable userRegistryAddress;
    address public immutable rwaNftAddress;

    uint256 public constant VOTING_DURATION = 3 days;
    uint256 public constant VOTE_THRESHOLD_PERCENTAGE = 70; // 70% votes needed
    uint256 public constant MIN_VOTERS = 3; // Minimum number of voters required

    struct ValuationProposal {
        uint256 proposedValue;
        address proposer;
        uint256 votesFor;
        uint256 votesAgainst;
        uint256 voterCount;
        uint256 startTime;
        bool isFinalized;
        bool isApproved;
        mapping(address => bool) hasVoted;
    }

    struct CollateralRequest {
        address borrower;
        uint256 nftId;
        bytes32 legalDocsHash;
        uint256 requestedAmount;
        bool isValuated;
        bool isLegallyVerified;
        bool isFinalized;
        bool isLoanTermsAgreed;     // Did borrower agree to loan terms?
        bool isLegallyFinalized;    // Legal agent final sign-off after documents
        uint256 finalValue;
        uint256 loanTermLength;
        uint256 interestRate;
        uint256 maxLoanAmount;      // Maximum loan amount based on collateral value
    }

    // Stores one active proposal per RwaNFT ID
    mapping(uint256 => ValuationProposal) public valuationProposals;
    
    // Stores collateral requests
    mapping(uint256 => CollateralRequest) public collateralRequests;
    
    // Maps NFT ID to its current official valuation
    mapping(uint256 => uint256) public officialValuations;

    // Tracks the last evaluation time for each NFT
    mapping(uint256 => uint256) public lastEvaluationTime;
    
    // Constants for health factor calculation
    uint256 public constant HEALTH_FACTOR_DENOMINATOR = 100; // Health factor is expressed as percentage
    uint256 public constant HEALTH_FACTOR_THRESHOLD = 100; // Below 100% (1.0) is unhealthy
    uint256 public constant MAX_LTV = 70; // Maximum loan-to-value ratio (70%)
    uint256 public constant EVALUATION_INTERVAL = 7 days; // Re-evaluate every 7 days

    event CollateralRequestSubmitted(
        uint256 indexed nftId,
        address indexed borrower,
        bytes32 legalDocsHash,
        uint256 requestedAmount
    );

    event ValuationProposed(
        uint256 indexed nftId,
        address indexed proposer,
        uint256 proposedValue
    );

    event VoteCast(
        uint256 indexed nftId,
        address indexed voter,
        bool inFavor
    );

    event ValuationFinalized(
        uint256 indexed nftId,
        uint256 finalValue,
        bool approved
    );

    event LegalVerificationUpdated(
        uint256 indexed nftId,
        bool verified,
        address legalAgent
    );

    event TermsFinalized(
        uint256 indexed nftId,
        uint256 loanAmount,
        uint256 interestRate,
        uint256 termLength
    );

    event LegallyFinalized(
        uint256 indexed nftId,
        address legalAgent
    );

    event BorrowerAgreedToTerms(
        uint256 indexed nftId,
        address indexed borrower
    );

    event CollateralRevaluationRequested(uint256 indexed nftId);
    event CollateralRevaluated(uint256 indexed nftId, uint256 oldValue, uint256 newValue);
    event UnhealthyLoanDetected(uint256 indexed nftId, uint256 healthFactor);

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

    function submitCollateralRequest(
        uint256 _nftId,
        bytes32 _legalDocsHash,
        uint256 _requestedAmount
    ) external nonReentrant {
        require(
            IERC721(rwaNftAddress).ownerOf(_nftId) == msg.sender,
            "Not the NFT owner"
        );
        
        CollateralRequest storage request = collateralRequests[_nftId];
        require(!request.isValuated, "Request already exists");

        collateralRequests[_nftId] = CollateralRequest({
            borrower: msg.sender,
            nftId: _nftId,
            legalDocsHash: _legalDocsHash,
            requestedAmount: _requestedAmount,
            isValuated: false,
            isLegallyVerified: false,
            isFinalized: false,
            isLoanTermsAgreed: false,
            isLegallyFinalized: false,
            finalValue: 0,
            loanTermLength: 0,
            interestRate: 0,
            maxLoanAmount: 0
        });

        emit CollateralRequestSubmitted(_nftId, msg.sender, _legalDocsHash, _requestedAmount);
    }

    function proposeValuation(uint256 _nftId, uint256 _proposedValue) external {
        require(
            IIdentityAndReputation(identityAndReputationAddress).getAgentRole(msg.sender) == 
            IdentityAndReputation.AgentRole.RWA_AGENT,
            "Not an RWA agent"
        );
        
        CollateralRequest storage request = collateralRequests[_nftId];
        require(!request.isValuated, "Already valuated");

        ValuationProposal storage proposal = valuationProposals[_nftId];
        require(!proposal.isFinalized, "Previous proposal not finalized");

        // Reset or initialize the proposal
        proposal.proposedValue = _proposedValue;
        proposal.proposer = msg.sender;
        proposal.votesFor = 1; // Proposer automatically votes in favor
        proposal.votesAgainst = 0;
        proposal.voterCount = 1;
        proposal.startTime = block.timestamp;
        proposal.isFinalized = false;
        proposal.isApproved = false;
        proposal.hasVoted[msg.sender] = true;

        emit ValuationProposed(_nftId, msg.sender, _proposedValue);
    }

    function voteOnValuation(uint256 _nftId, bool _inFavor) external {
        require(
            IIdentityAndReputation(identityAndReputationAddress).getAgentRole(msg.sender) == 
            IdentityAndReputation.AgentRole.RWA_AGENT,
            "Not an RWA agent"
        );

        ValuationProposal storage proposal = valuationProposals[_nftId];
        require(!proposal.isFinalized, "Proposal already finalized");
        require(!proposal.hasVoted[msg.sender], "Already voted");
        require(msg.sender != proposal.proposer, "Proposer cannot vote again");
        require(
            block.timestamp <= proposal.startTime + VOTING_DURATION,
            "Voting period ended"
        );

        proposal.hasVoted[msg.sender] = true;
        proposal.voterCount++;
        
        if (_inFavor) {
            proposal.votesFor++;
        } else {
            proposal.votesAgainst++;
        }

        emit VoteCast(_nftId, msg.sender, _inFavor);

        // Check if we can finalize
        if (canFinalizeValuation(_nftId)) {
            _finalizeValuation(_nftId);
        }
    }

    function canFinalizeValuation(uint256 _nftId) public view returns (bool) {
        ValuationProposal storage proposal = valuationProposals[_nftId];
        
        if (proposal.isFinalized || proposal.voterCount < MIN_VOTERS) {
            return false;
        }

        uint256 totalVotes = proposal.votesFor + proposal.votesAgainst;
        if (totalVotes == 0) return false;

        uint256 approvalPercentage = (proposal.votesFor * 100) / totalVotes;
        return approvalPercentage >= VOTE_THRESHOLD_PERCENTAGE;
    }

    function _finalizeValuation(uint256 _nftId) internal {
        ValuationProposal storage proposal = valuationProposals[_nftId];
        CollateralRequest storage request = collateralRequests[_nftId];

        uint256 totalVotes = proposal.votesFor + proposal.votesAgainst;
        uint256 approvalPercentage = (proposal.votesFor * 100) / totalVotes;
        
        proposal.isFinalized = true;
        proposal.isApproved = approvalPercentage >= VOTE_THRESHOLD_PERCENTAGE;

        if (proposal.isApproved) {
            request.isValuated = true;
            request.finalValue = proposal.proposedValue;
            officialValuations[_nftId] = proposal.proposedValue;
        }

        emit ValuationFinalized(_nftId, proposal.proposedValue, proposal.isApproved);
    }

    function finalizeValuation(uint256 _nftId) external {
        require(
            block.timestamp > valuationProposals[_nftId].startTime + VOTING_DURATION,
            "Voting period not ended yet"
        );
        require(!valuationProposals[_nftId].isFinalized, "Valuation already finalized");
        require(canFinalizeValuation(_nftId), "Cannot finalize: conditions not met");
        
        _finalizeValuation(_nftId);
    }

    function verifyLegalDocuments(uint256 _nftId, bool _isVerified) external {
        require(
            IIdentityAndReputation(identityAndReputationAddress).getAgentRole(msg.sender) == 
            IdentityAndReputation.AgentRole.LEGAL_OFFICIAL,
            "Not a legal agent"
        );

        CollateralRequest storage request = collateralRequests[_nftId];
        require(request.isValuated, "Not yet valuated");
        require(!request.isLegallyVerified, "Already legally verified");

        request.isLegallyVerified = _isVerified;
        
        emit LegalVerificationUpdated(_nftId, _isVerified, msg.sender);
    }

    function finalizeTerms(
        uint256 _nftId,
        uint256 _interestRate,
        uint256 _termLength,
        uint256 _maxLoanAmount
    ) external onlyOwner {
        CollateralRequest storage request = collateralRequests[_nftId];
        require(request.isValuated, "Not yet valuated");
        require(request.isLegallyVerified, "Not legally verified");
        require(!request.isFinalized, "Already finalized");
        require(_maxLoanAmount <= request.finalValue * 70 / 100, "Loan amount too high"); // Max 70% LTV

        request.interestRate = _interestRate;
        request.loanTermLength = _termLength;
        request.maxLoanAmount = _maxLoanAmount;
        request.isFinalized = true;

        emit TermsFinalized(
            _nftId,
            _maxLoanAmount,
            _interestRate,
            _termLength
        );
    }

    function agreeToTerms(uint256 _nftId) external {
        CollateralRequest storage request = collateralRequests[_nftId];
        require(request.borrower == msg.sender, "Not the borrower");
        require(request.isFinalized, "Terms not finalized");
        require(!request.isLoanTermsAgreed, "Already agreed");

        request.isLoanTermsAgreed = true;
        emit BorrowerAgreedToTerms(_nftId, msg.sender);
    }

    function confirmLegalFinalization(uint256 _nftId) external {
        require(
            IIdentityAndReputation(identityAndReputationAddress).getAgentRole(msg.sender) == 
            IdentityAndReputation.AgentRole.LEGAL_OFFICIAL,
            "Not a legal agent"
        );

        CollateralRequest storage request = collateralRequests[_nftId];
        require(request.isFinalized, "Terms not finalized");
        require(request.isLoanTermsAgreed, "Borrower has not agreed to terms");
        require(!request.isLegallyFinalized, "Already legally finalized");

        request.isLegallyFinalized = true;
        emit LegallyFinalized(_nftId, msg.sender);
    }

    function getCollateralValue(uint256 _nftId) external view returns (uint256) {
        return officialValuations[_nftId];
    }

    /**
     * @notice Returns the complete collateral request information for external contracts
     * @param _nftId The ID of the NFT collateral
     * @return borrower The address of the borrower
     * @return nftId The ID of the NFT being used as collateral
     * @return legalDocsHash The hash of associated legal documents
     * @return requestedAmount The amount requested for the loan
     * @return isValuated Whether the collateral has been valuated
     * @return isLegallyVerified Whether the collateral has been legally verified
     * @return isFinalized Whether the request has been finalized
     */
    function getCollateralRequestDetails(uint256 _nftId) external view returns (
        address borrower,
        uint256 nftId,
        bytes32 legalDocsHash,
        uint256 requestedAmount,
        bool isValuated,
        bool isLegallyVerified,
        bool isFinalized,
        bool isLoanTermsAgreed,
        bool isLegallyFinalized,
        uint256 finalValue,
        uint256 loanTermLength,
        uint256 interestRate,
        uint256 maxLoanAmount
    ) {
        CollateralRequest storage request = collateralRequests[_nftId];
        
        return (
            request.borrower,
            request.nftId,
            request.legalDocsHash,
            request.requestedAmount,
            request.isValuated,
            request.isLegallyVerified,
            request.isFinalized,
            request.isLoanTermsAgreed,
            request.isLegallyFinalized,
            request.finalValue,
            request.loanTermLength,
            request.interestRate,
            request.maxLoanAmount
        );
    }

    /**
     * @notice Request a re-evaluation of the collateral value
     * @param _nftId The NFT ID to re-evaluate
     */
    function requestCollateralRevaluation(uint256 _nftId) external {
        require(
            block.timestamp >= lastEvaluationTime[_nftId] + EVALUATION_INTERVAL || 
            lastEvaluationTime[_nftId] == 0,
            "Too soon for re-evaluation"
        );
        
        require(
            officialValuations[_nftId] > 0,
            "Collateral not initially valuated"
        );
        
        // Reset any existing valuation proposal
        delete valuationProposals[_nftId];
        
        lastEvaluationTime[_nftId] = block.timestamp;
        emit CollateralRevaluationRequested(_nftId);
    }
    
    /**
     * @notice Updates the collateral value after successful re-evaluation
     * @param _nftId The NFT ID that was re-evaluated
     */
    function _finalizeRevaluation(uint256 _nftId) internal {
        ValuationProposal storage proposal = valuationProposals[_nftId];
        uint256 oldValue = officialValuations[_nftId];
        uint256 newValue = proposal.proposedValue;
        
        // Update the official valuation
        officialValuations[_nftId] = newValue;
        
        emit CollateralRevaluated(_nftId, oldValue, newValue);
    }
    
    /**
     * @notice Calculate the health factor of a loan
     * @param _nftId The collateral NFT ID
     * @param _loanAmount The outstanding loan amount (including interest)
     * @return The health factor as a percentage (100 = 100% = 1.0)
     */
    function getHealthFactor(uint256 _nftId, uint256 _loanAmount) external view returns (uint256) {
        uint256 collateralValue = officialValuations[_nftId];
        if (_loanAmount == 0 || collateralValue == 0) return 0;
        
        // Health factor = (collateralValue / loanAmount) * 100
        return (collateralValue * HEALTH_FACTOR_DENOMINATOR) / _loanAmount;
    }
    
    /**
     * @notice Check if a loan is healthy based on current collateral valuation
     * @param _nftId The collateral NFT ID
     * @param _loanAmount The outstanding loan amount
     * @return True if the loan is healthy, false otherwise
     */
    function isLoanHealthy(uint256 _nftId, uint256 _loanAmount) external view returns (bool) {
        uint256 healthFactor = this.getHealthFactor(_nftId, _loanAmount);
        return healthFactor >= HEALTH_FACTOR_THRESHOLD;
    }
}