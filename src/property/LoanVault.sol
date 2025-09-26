// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ICollateralOracle {
    function getHealthFactor(uint256 collateralId, uint256 loanAmount) external view returns (uint256);
    function getCollateralValue(uint256 collateralId) external view returns (uint256);
    function requestCollateralRevaluation(uint256 collateralId) external;
    function getCollateralRequestDetails(uint256 collateralId) external view returns (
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
    );
    function submitCollateralRequest(
        uint256 nftId,
        bytes32 legalDocsHash,
        uint256 requestedAmount
    ) external;
}

interface IRwaNFT {
    function depositAsCollateral(uint256 tokenId, address loanVault) external;
    function releaseCollateral(uint256 tokenId, address to) external;
    function transferLiquidatedAsset(uint256 tokenId, address to, uint256 liquidationPrice) external;
    function isCollateralized(uint256 tokenId) external view returns (bool);
    function getLoanVault(uint256 tokenId) external view returns (address);
    function isLiquidatedAsset(uint256 tokenId) external view returns (bool);
}

interface IIdentityAndReputation {
    function updateReputationScore(address user, int256 change) external;
}

contract LoanVault is Ownable, IERC721Receiver, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    address public immutable rwaNftAddress;
    address public immutable stablecoinAddress;
    address public immutable userRegistryAddress;
    address public immutable collateralOracleAddress;
    address public immutable identityAndReputationAddress;

    uint256 public constant EVALUATION_INTERVAL = 7 days;
    uint256 public constant HEALTH_FACTOR_THRESHOLD = 100; // 100% is the minimum healthy level
    mapping(uint256 => uint256) public lastEvaluationTime;

    struct LoanTerms {
        uint256 loanAmount;
        uint256 interestRate;
        uint256 duration;
        uint256 totalRepayment;
        bool isAgreed;
    }

    struct Loan {
        address borrower;
        uint256 loanAmount;
        uint256 collateralId;
        uint256 repaymentAmount; // Loan amount + interest
        uint256 repaymentDue;
        bool isRepaid;
        bool isLiquidated;
        bool isLiquidationActive;
        LoanTerms terms;
    }

    uint256 public loanCounter;
    mapping(uint256 => Loan) public loans;
    mapping(uint256 => uint256) public loanByCollateralId;

    event LoanIssued(uint256 indexed loanId, address indexed borrower, uint256 collateralId, uint256 amount, uint256 repaymentAmount);
    event LoanRepaid(uint256 indexed loanId, address indexed borrower);
    event LiquidationActivated(uint256 indexed loanId, uint256 repaymentNeeded, uint256 collateralValue);
    event LoanLiquidated(uint256 indexed loanId, address indexed liquidator);
    event LoanTermsProposed(uint256 indexed loanId, uint256 collateralId, uint256 loanAmount, uint256 interestRate, uint256 duration);
    event LoanTermsAgreed(uint256 indexed loanId, address indexed borrower);
    event LoanRequestInitiated(address indexed borrower, uint256 indexed collateralId, uint256 requestedAmount);

    constructor(
        address _rwaNftAddress,
        address _stablecoinAddress,
        address _userRegistryAddress,
        address _collateralOracleAddress,
        address _identityAndReputationAddress,
        address _initialOwner
    ) Ownable(_initialOwner) {
        rwaNftAddress = _rwaNftAddress;
        stablecoinAddress = _stablecoinAddress;
        userRegistryAddress = _userRegistryAddress;
        collateralOracleAddress = _collateralOracleAddress;
        identityAndReputationAddress = _identityAndReputationAddress;
    }

    function onERC721Received(
        address,  // operator
        address,  // from
        uint256,  // tokenId
        bytes calldata  // data
    ) external view override returns (bytes4) {
        require(msg.sender == rwaNftAddress, "Invalid token received");
        return this.onERC721Received.selector;
    }

    function depositCollateralAndBorrow(
        uint256 _collateralId,
        uint256 _loanAmount
    ) external nonReentrant whenNotPaused {
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        ERC721 rwaNft = ERC721(rwaNftAddress);

        require(userRegistry.isRegistered(msg.sender), "User not registered");
        require(rwaNft.ownerOf(_collateralId) == address(this), "NFT not in vault");
        require(loanByCollateralId[_collateralId] == 0, "Collateral is already in use for a loan");

        // Calculate repayment amount with 10% annual interest
        uint256 repaymentAmount = _loanAmount + ((_loanAmount * 10) / 100);

        loanCounter++;
        uint256 currentLoanId = loanCounter;
        
        loans[currentLoanId] = Loan({
            borrower: msg.sender,
            loanAmount: _loanAmount,
            collateralId: _collateralId,
            repaymentAmount: repaymentAmount,
            repaymentDue: block.timestamp + 365 days,
            isRepaid: false,
            isLiquidated: false,
            isLiquidationActive: false,
            terms: LoanTerms({
                loanAmount: _loanAmount,
                interestRate: 10,
                duration: 365 days,
                totalRepayment: repaymentAmount,
                isAgreed: true
            })
        });
        
        loanByCollateralId[_collateralId] = currentLoanId;
        lastEvaluationTime[currentLoanId] = block.timestamp;

        IERC20 stablecoin = IERC20(stablecoinAddress);
        stablecoin.transfer(msg.sender, _loanAmount);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 10);
        
        emit LoanIssued(currentLoanId, msg.sender, _collateralId, _loanAmount, repaymentAmount);
    }

    function repayLoanAndReclaim(uint256 _loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[_loanId];

        require(loan.borrower == msg.sender, "You are not the borrower");
        require(!loan.isRepaid, "Loan has already been repaid");
        require(!loan.isLiquidated, "Loan has been liquidated");

        IERC20 stablecoin = IERC20(stablecoinAddress);
        stablecoin.transferFrom(msg.sender, address(this), loan.repaymentAmount);

        loan.isRepaid = true;
        
        // Reset collateral mapping
        loanByCollateralId[loan.collateralId] = 0;

        // Transfer liquidated asset to the liquidator using the specialized transfer method
        IRwaNFT rwaNft = IRwaNFT(rwaNftAddress);
        rwaNft.transferLiquidatedAsset(loan.collateralId, msg.sender, loan.repaymentAmount);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 50);

        emit LoanRepaid(_loanId, msg.sender);
    }

    function checkAndLiquidateLoan(uint256 _loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[_loanId];
        
        require(!loan.isRepaid && !loan.isLiquidated, "Loan is no longer active");
        require(block.timestamp >= lastEvaluationTime[_loanId] + EVALUATION_INTERVAL, "Evaluation not yet due");

        ICollateralOracle collateralOracle = ICollateralOracle(collateralOracleAddress);
        uint256 healthFactor = collateralOracle.getHealthFactor(loan.collateralId, loan.repaymentAmount);
        uint256 collateralValue = _getCollateralValue(loan.collateralId);
        
        if (healthFactor < HEALTH_FACTOR_THRESHOLD) {
            // Only mark for liquidation if there's positive equity
            if (collateralValue > loan.repaymentAmount) {
                loan.isLiquidationActive = true;
                
                // Request revaluation from oracle to confirm valuation before liquidation
                collateralOracle.requestCollateralRevaluation(loan.collateralId);
                
                // Notify all parties about the liquidation activation
                emit LiquidationActivated(_loanId, loan.repaymentAmount, collateralValue);
                
                // Update borrower's reputation
                IIdentityAndReputation(identityAndReputationAddress)
                    .updateReputationScore(loan.borrower, -25);
            }
        } else if (loan.isLiquidationActive && healthFactor >= HEALTH_FACTOR_THRESHOLD) {
            // If health has recovered, deactivate liquidation
            loan.isLiquidationActive = false;
        }
        
        lastEvaluationTime[_loanId] = block.timestamp;
    }

    function _getCollateralValue(uint256 _collateralId) internal view returns (uint256) {
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        return oracle.getCollateralValue(_collateralId);
    }
    
    /**
     * @notice Gets detailed information about a loan
     * @param _loanId The ID of the loan to query
     * @return borrower The borrower address
     * @return loanAmount The loan amount
     * @return collateralId The NFT collateral ID
     * @return repaymentAmount The total repayment amount
     * @return repaymentDue The timestamp when repayment is due
     * @return isRepaid Whether the loan is repaid
     * @return isLiquidated Whether the loan is liquidated
     * @return isLiquidationActive Whether liquidation is active
     */
    function getLoanById(uint256 _loanId) external view returns (
        address borrower,
        uint256 loanAmount,
        uint256 collateralId,
        uint256 repaymentAmount,
        uint256 repaymentDue,
        bool isRepaid,
        bool isLiquidated,
        bool isLiquidationActive
    ) {
        Loan storage loan = loans[_loanId];
        return (
            loan.borrower,
            loan.loanAmount,
            loan.collateralId,
            loan.repaymentAmount,
            loan.repaymentDue,
            loan.isRepaid,
            loan.isLiquidated,
            loan.isLiquidationActive
        );
    }

    function executeLiquidation(uint256 _loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[_loanId];
        require(loan.isLiquidationActive, "Loan not in liquidation state");
        require(!loan.isLiquidated, "Loan already liquidated");
        require(!loan.isRepaid, "Loan already repaid");

        // Get current collateral value to ensure it's profitable
        uint256 collateralValue = _getCollateralValue(loan.collateralId);
        require(collateralValue > loan.repaymentAmount, "No profit opportunity");

        // Check that liquidator is registered
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        require(userRegistry.isRegistered(msg.sender), "Liquidator not registered");

        // Transfer the repayment amount from liquidator to contract
        IERC20 stablecoin = IERC20(stablecoinAddress);
        require(
            stablecoin.transferFrom(msg.sender, address(this), loan.repaymentAmount),
            "Transfer failed"
        );

        // Mark loan as liquidated
        loan.isLiquidated = true;
        loan.isLiquidationActive = false;
        
        // Reset collateral mapping
        loanByCollateralId[loan.collateralId] = 0;

        // Transfer liquidated asset to the liquidator using the specialized transfer method
        IRwaNFT rwaNft = IRwaNFT(rwaNftAddress);
        rwaNft.transferLiquidatedAsset(loan.collateralId, msg.sender, loan.repaymentAmount);

        // Update reputation score of the borrower
        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(loan.borrower, -50);

        emit LoanLiquidated(_loanId, msg.sender);
    }

    function getActiveLiquidations() external view returns (uint256[] memory) {
        uint256 count = 0;
        
        // First count how many active liquidations we have
        for (uint256 i = 1; i <= loanCounter; i++) {
            if (loans[i].isLiquidationActive) {
                count++;
            }
        }
        
        // Create array of correct size
        uint256[] memory activeLiquidations = new uint256[](count);
        uint256 index = 0;
        
        // Fill the array
        for (uint256 i = 1; i <= loanCounter; i++) {
            if (loans[i].isLiquidationActive) {
                activeLiquidations[index] = i;
                index++;
            }
        }
        
        return activeLiquidations;
    }

    function proposeLoanTerms(
        uint256 _collateralId,
        uint256 _loanAmount,
        uint256 _interestRate,
        uint256 _duration
    ) external onlyOwner {
        require(_loanAmount > 0, "Invalid loan amount");
        require(_interestRate > 0, "Invalid interest rate");
        require(_duration > 0, "Invalid duration");

        uint256 totalRepayment = _loanAmount + ((_loanAmount * _interestRate * _duration) / (365 days * 100));
        
        uint256 loanId = loanByCollateralId[_collateralId];
        require(loanId == 0, "Loan already exists");

        loanCounter++;
        loans[loanCounter] = Loan({
            borrower: ERC721(rwaNftAddress).ownerOf(_collateralId),
            loanAmount: _loanAmount,
            collateralId: _collateralId,
            repaymentAmount: totalRepayment,
            repaymentDue: 0, // Will be set when loan is finalized
            isRepaid: false,
            isLiquidated: false,
            isLiquidationActive: false,
            terms: LoanTerms({
                loanAmount: _loanAmount,
                interestRate: _interestRate,
                duration: _duration,
                totalRepayment: totalRepayment,
                isAgreed: false
            })
        });

        loanByCollateralId[_collateralId] = loanCounter;
        
        emit LoanTermsProposed(loanCounter, _collateralId, _loanAmount, _interestRate, _duration);
    }

    function agreeToLoanTerms(uint256 _loanId) external nonReentrant {
        Loan storage loan = loans[_loanId];
        require(loan.borrower == msg.sender, "Not the borrower");
        require(!loan.terms.isAgreed, "Already agreed");
        
        loan.terms.isAgreed = true;
        emit LoanTermsAgreed(_loanId, msg.sender);
    }

    function finalizeLoanAndTransfer(uint256 _loanId) external nonReentrant {
        Loan storage loan = loans[_loanId];
        require(loan.terms.isAgreed, "Terms not agreed");
        
        // Get collateral request details from oracle
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        
        // Verify legal finalization is complete
        (
            ,  // borrower
            ,  // nftId
            ,  // legalDocsHash
            ,  // requestedAmount
            ,  // isValuated
            ,  // isLegallyVerified
            ,  // isFinalized
            ,  // isLoanTermsAgreed
            bool isLegallyFinalized,
            ,  // finalValue
            ,  // loanTermLength
            ,  // interestRate
            // maxLoanAmount
        ) = oracle.getCollateralRequestDetails(loan.collateralId);
        
        require(isLegallyFinalized, "Legal process not complete");

        loan.repaymentDue = block.timestamp + loan.terms.duration;
        
        IERC20(stablecoinAddress).transfer(loan.borrower, loan.terms.loanAmount);
        
        emit LoanIssued(_loanId, loan.borrower, loan.collateralId, loan.terms.loanAmount, loan.repaymentAmount);
    }

    function accessLoanFunds(uint256 _collateralId) external nonReentrant whenNotPaused {
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        ERC721 rwaNft = ERC721(rwaNftAddress);
        
        // Check that the user is registered
        require(userRegistry.isRegistered(msg.sender), "User not registered");
        
        // Check that the NFT is owned by the vault
        require(rwaNft.ownerOf(_collateralId) == address(this), "NFT not in vault");
        
        // Get collateral request details
        (
            address borrower,
            ,  // nftId
            ,  // legalDocsHash
            ,  // requestedAmount
            bool isValuated,
            bool isLegallyVerified,
            bool isFinalized,
            bool isLoanTermsAgreed,
            bool isLegallyFinalized,
            ,  // finalValue
            uint256 loanTermLength,
            uint256 interestRate,
            uint256 maxLoanAmount
        ) = oracle.getCollateralRequestDetails(_collateralId);
        
        // Verify all conditions are met
        require(borrower == msg.sender, "Not the borrower");
        require(isValuated, "Collateral not valuated");
        require(isLegallyVerified, "Legal verification not complete");
        require(isFinalized, "Terms not finalized");
        require(isLoanTermsAgreed, "Terms not agreed to");
        require(isLegallyFinalized, "Legal finalization not complete");
        require(loanByCollateralId[_collateralId] == 0, "Collateral already used for loan");

        // Calculate repayment amount
        uint256 interest = (maxLoanAmount * interestRate * loanTermLength) / (100 * 365 days);
        uint256 totalRepayment = maxLoanAmount + interest;
        
        // Create new loan
        loanCounter++;
        uint256 currentLoanId = loanCounter;
        
        loans[currentLoanId] = Loan({
            borrower: msg.sender,
            loanAmount: maxLoanAmount,
            collateralId: _collateralId,
            repaymentAmount: totalRepayment,
            repaymentDue: block.timestamp + loanTermLength,
            isRepaid: false,
            isLiquidated: false,
            isLiquidationActive: false,
            terms: LoanTerms({
                loanAmount: maxLoanAmount,
                interestRate: interestRate,
                duration: loanTermLength,
                totalRepayment: totalRepayment,
                isAgreed: true
            })
        });
        
        loanByCollateralId[_collateralId] = currentLoanId;
        lastEvaluationTime[currentLoanId] = block.timestamp;

        // Transfer the funds to the borrower
        IERC20 stablecoin = IERC20(stablecoinAddress);
        stablecoin.transfer(msg.sender, maxLoanAmount);

        // Update reputation
        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 10);
        
        emit LoanIssued(currentLoanId, msg.sender, _collateralId, maxLoanAmount, totalRepayment);
    }

    /**
     * @notice Deposits NFT collateral and initiates the loan request process
     * @param _collateralId The NFT ID to use as collateral
     * @param _legalDocsHash Hash of legal documents related to the property
     * @param _requestedAmount Requested loan amount
     */
    function depositNFTAndRequestLoan(
        uint256 _collateralId,
        bytes32 _legalDocsHash,
        uint256 _requestedAmount
    ) external nonReentrant whenNotPaused {
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        
        // Check that user is registered
        require(userRegistry.isRegistered(msg.sender), "User not registered");
        
        // Check that NFT is not already used as collateral
        require(loanByCollateralId[_collateralId] == 0, "NFT already used as collateral");
        
        // Transfer NFT to vault (will be handled by RwaNFT contract's depositAsCollateral)
        IRwaNFT rwaNft = IRwaNFT(rwaNftAddress);
        rwaNft.depositAsCollateral(_collateralId, address(this));
        
        // Submit collateral request to oracle
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        oracle.submitCollateralRequest(_collateralId, _legalDocsHash, _requestedAmount);
        
        emit LoanRequestInitiated(msg.sender, _collateralId, _requestedAmount);
    }

    /**
     * @notice Checks if a loan needs health evaluation based on the evaluation interval
     * @param _loanId The ID of the loan to check
     * @return True if evaluation is needed, false otherwise
     */
    function isEvaluationDue(uint256 _loanId) public view returns (bool) {
        Loan storage loan = loans[_loanId];
        
        // Don't evaluate repaid or liquidated loans
        if (loan.isRepaid || loan.isLiquidated) {
            return false;
        }
        
        return block.timestamp >= lastEvaluationTime[_loanId] + EVALUATION_INTERVAL;
    }
    
    /**
     * @notice Gets the current health factor of a loan
     * @param _loanId The ID of the loan to check
     * @return The health factor as a percentage
     */
    function getLoanHealthFactor(uint256 _loanId) public view returns (uint256) {
        Loan storage loan = loans[_loanId];
        
        if (loan.isRepaid || loan.isLiquidated) {
            return 0;
        }
        
        ICollateralOracle collateralOracle = ICollateralOracle(collateralOracleAddress);
        return collateralOracle.getHealthFactor(loan.collateralId, loan.repaymentAmount);
    }
    
    /**
     * @notice Checks if a loan is healthy based on its current health factor
     * @param _loanId The ID of the loan to check
     * @return True if the loan is healthy, false otherwise
     */
    function isLoanHealthy(uint256 _loanId) public view returns (bool) {
        return getLoanHealthFactor(_loanId) >= HEALTH_FACTOR_THRESHOLD;
    }
    
    /**
     * @notice Scheduler function to check and update health of all active loans
     * @param _batchSize Number of loans to process in one transaction (to avoid gas limits)
     * @param _startId The loan ID to start processing from
     * @return nextStartId The ID to start from in the next batch, or 0 if complete
     */
    function batchCheckLoansHealth(uint256 _batchSize, uint256 _startId) external returns (uint256 nextStartId) {
        require(_batchSize > 0, "Batch size must be positive");
        
        uint256 processedCount = 0;
        uint256 currentId = _startId > 0 ? _startId : 1;
        
        while (processedCount < _batchSize && currentId <= loanCounter) {
            if (isEvaluationDue(currentId)) {
                _checkLoanHealth(currentId);
                processedCount++;
            }
            
            currentId++;
        }
        
        return currentId <= loanCounter ? currentId : 0;
    }
    
    /**
     * @notice Internal function to evaluate a loan's health and mark for liquidation if necessary
     * @param _loanId The ID of the loan to check
     */
    function _checkLoanHealth(uint256 _loanId) internal {
        Loan storage loan = loans[_loanId];
        
        // Skip if loan is not active
        if (loan.isRepaid || loan.isLiquidated) {
            return;
        }
        
        uint256 healthFactor = getLoanHealthFactor(_loanId);
        lastEvaluationTime[_loanId] = block.timestamp;
        
        // If health is below threshold, mark for liquidation
        if (healthFactor < HEALTH_FACTOR_THRESHOLD) {
            uint256 collateralValue = _getCollateralValue(loan.collateralId);
            
            // Only mark for liquidation if there's still positive equity
            if (collateralValue > loan.repaymentAmount) {
                loan.isLiquidationActive = true;
                emit LiquidationActivated(_loanId, loan.repaymentAmount, collateralValue);
            }
        }
    }


}