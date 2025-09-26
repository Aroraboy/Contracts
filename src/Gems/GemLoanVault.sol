// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {RwaGemNFT} from "./RwaGemNFT.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ICollateralOracle {
    function getHealthFactor(uint256 collateralId, uint256 loanAmount) external returns (uint256);
    function getCollateralValue(uint256 collateralId) external returns (uint256);
    function requestCollateralRevaluation(uint256 collateralId) external;
    function getMaxLoanAmount(uint256 collateralId) external returns (uint256);
    function isLoanHealthy(uint256 collateralId, uint256 loanAmount) external returns (bool);
}

interface IGemLendingPool {
    function transferToBorrower(address _to, uint256 _amount) external returns (bool);
    function receiveRepayment(address _borrower, uint256 _amount) external;
}

interface IRwaGemNFT {
    function depositAsCollateral(uint256 tokenId, address loanVault) external;
    function releaseCollateral(uint256 tokenId, address to) external;
    function transferLiquidatedAsset(uint256 tokenId, address to, uint256 liquidationPrice) external;
    function isCollateralized(uint256 tokenId) external view returns (bool);
    function getLoanVault(uint256 tokenId) external view returns (address);
    function transferFrom(address from, address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

/**
 * @title GemLoanVault
 * @dev Manages loans backed by RWA Gem NFTs as collateral
 */
contract GemLoanVault is Ownable, IERC721Receiver, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    address public immutable rwaGemNftAddress;
    address public immutable stablecoinAddress;
    address public immutable userRegistryAddress;
    address public immutable collateralOracleAddress;
    address public immutable gemLendingPoolAddress;

    uint256 public constant EVALUATION_INTERVAL = 1 days;
    uint256 public constant HEALTH_FACTOR_THRESHOLD = 100; // 100% is the minimum healthy level
    uint256 public constant LIQUIDATION_FEE = 5; // 5% fee for liquidators
    
    // Interest rate model parameters
    uint256 public baseBorrowRate = 3; // 3% annual base rate
    uint256 public baseUtilizationRate = 80; // 80% utilization threshold
    uint256 public maxBorrowRate = 15; // 15% max annual rate
    
    struct Loan {
        address borrower;
        uint256 loanAmount;
        uint256 collateralId;
        uint256 repaymentAmount; // Loan amount + interest
        uint256 repaymentDue;    // Timestamp when repayment is due
        bool isRepaid;
        bool isLiquidated;
        bool isLiquidationActive;
    }

    uint256 public loanCounter;
    mapping(uint256 => Loan) public loans;
    mapping(uint256 => uint256) public loanByCollateralId;
    mapping(uint256 => uint256) public lastEvaluationTime;
    
    // Store active liquidations for efficient querying
    uint256[] public activeLiquidations;
    mapping(uint256 => uint256) public liquidationIndexInArray;

    event LoanRequested(address indexed borrower, uint256 indexed collateralId);
    event LoanIssued(uint256 indexed loanId, address indexed borrower, uint256 collateralId, uint256 amount, uint256 repaymentAmount, uint256 repaymentDue);
    event LoanRepaid(uint256 indexed loanId, address indexed borrower);
    event LiquidationActivated(uint256 indexed loanId, uint256 repaymentNeeded, uint256 collateralValue);
    event LoanLiquidated(uint256 indexed loanId, address indexed liquidator, uint256 liquidationAmount);
    event CollateralRevaluationTriggered(uint256 indexed loanId, uint256 newCollateralValue);
    event InterestRateUpdated(uint256 baseBorrowRate, uint256 maxBorrowRate, uint256 baseUtilizationRate);

    constructor(
        address _rwaGemNftAddress,
        address _stablecoinAddress,
        address _userRegistryAddress,
        address _collateralOracleAddress,
        address _gemLendingPoolAddress,
        address initialOwner
    ) Ownable(initialOwner) {
        rwaGemNftAddress = _rwaGemNftAddress;
        stablecoinAddress = _stablecoinAddress;
        userRegistryAddress = _userRegistryAddress;
        collateralOracleAddress = _collateralOracleAddress;
        gemLendingPoolAddress = _gemLendingPoolAddress;
    }

    /**
     * @notice IERC721Receiver implementation
     */
    function onERC721Received(
        address operator,
        address from,
        uint256 tokenId,
        bytes calldata data
    ) external override returns (bytes4) {
        return this.onERC721Received.selector;
    }
    
    /**
     * @notice Request a loan using an RWA NFT as collateral
     * @param collateralId The ID of the NFT to use as collateral
     * @param loanAmount The requested loan amount
     * @param duration The loan duration in days
     */
    function requestLoan(
        uint256 collateralId,
        uint256 loanAmount,
        uint256 duration
    ) external nonReentrant whenNotPaused {
        require(duration > 0, "Duration must be positive");
        require(loanAmount > 0, "Loan amount must be positive");
        
        // Check if user is registered
        UserRegistry registry = UserRegistry(userRegistryAddress);
        require(registry.isRegistered(msg.sender), "User not registered");
        
        // Check if the NFT belongs to the borrower
        IRwaGemNFT nft = IRwaGemNFT(rwaGemNftAddress);
        require(nft.ownerOf(collateralId) == msg.sender, "Not the owner of the NFT");
        
        // Check if NFT is not already collateralized
        require(!nft.isCollateralized(collateralId), "NFT already collateralized");
        
        // Check if the loan amount is within the allowed limits
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        uint256 maxLoanAmount = oracle.getMaxLoanAmount(collateralId);
        require(loanAmount <= maxLoanAmount, "Loan amount exceeds maximum allowed");
        
        // Calculate interest rate based on user's reputation
        uint256 userReputation = registry.getReputationScore(msg.sender);
        uint256 interestRate = calculateInterestRate(userReputation);
        
        // Calculate repayment amount with interest
        uint256 interest = (loanAmount * interestRate * duration) / (365 * 100);
        uint256 repaymentAmount = loanAmount + interest;
        
        // Transfer NFT to this contract as collateral
        nft.transferFrom(msg.sender, address(this), collateralId);
        
        // Mark the NFT as collateralized
        nft.depositAsCollateral(collateralId, address(this));
        
        // Create the loan
        uint256 loanId = loanCounter;
        loanCounter++;
        
        uint256 repaymentDue = block.timestamp + (duration * 1 days);
        
        loans[loanId] = Loan({
            borrower: msg.sender,
            loanAmount: loanAmount,
            collateralId: collateralId,
            repaymentAmount: repaymentAmount,
            repaymentDue: repaymentDue,
            isRepaid: false,
            isLiquidated: false,
            isLiquidationActive: false
        });
        
        loanByCollateralId[collateralId] = loanId;
        lastEvaluationTime[loanId] = block.timestamp;
        
        // Transfer the loan amount to the borrower
        IGemLendingPool lendingPool = IGemLendingPool(gemLendingPoolAddress);
        require(lendingPool.transferToBorrower(msg.sender, loanAmount), "Transfer failed");
        
        // Update borrower's reputation score
        registry.updateReputationScore(msg.sender, 10);
        
        emit LoanIssued(loanId, msg.sender, collateralId, loanAmount, repaymentAmount, repaymentDue);
    }
    
    /**
     * @notice Repay a loan
     * @param loanId The ID of the loan to repay
     */
    function repayLoan(uint256 loanId) external nonReentrant {
        Loan storage loan = loans[loanId];
        
        require(!loan.isRepaid, "Loan already repaid");
        require(!loan.isLiquidated, "Loan already liquidated");
        require(loan.borrower == msg.sender, "Not the borrower");
        
        // Transfer repayment amount from borrower to lending pool
        IERC20 stablecoin = IERC20(stablecoinAddress);
        bool transferSuccess = stablecoin.transferFrom(msg.sender, address(this), loan.repaymentAmount);
        require(transferSuccess, "Transfer from borrower failed");
        
        // Approve lending pool to take the repayment
        bool approveSuccess = stablecoin.approve(gemLendingPoolAddress, loan.repaymentAmount);
        require(approveSuccess, "Approval to lending pool failed");
        
        // Notify lending pool of repayment
        IGemLendingPool(gemLendingPoolAddress).receiveRepayment(msg.sender, loan.repaymentAmount);
        
        // Release the collateral
        IRwaGemNFT(rwaGemNftAddress).releaseCollateral(loan.collateralId, loan.borrower);
        
        // Mark loan as repaid
        loan.isRepaid = true;
        
        // If loan was in liquidation process, remove it
        if (loan.isLiquidationActive) {
            _removeLoanFromLiquidation(loanId);
        }
        
        // Update borrower's reputation score
        UserRegistry(userRegistryAddress).updateReputationScore(msg.sender, 20);
        
        emit LoanRepaid(loanId, msg.sender);
    }
    
    /**
     * @notice Liquidate a loan that is unhealthy or past due
     * @param loanId The ID of the loan to liquidate
     */
    function liquidateLoan(uint256 loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[loanId];
        
        require(!loan.isRepaid, "Loan already repaid");
        require(!loan.isLiquidated, "Loan already liquidated");
        require(loan.isLiquidationActive, "Loan not available for liquidation");
        
        // Check if user is registered
        UserRegistry registry = UserRegistry(userRegistryAddress);
        require(registry.isRegistered(msg.sender), "User not registered");
        
        // Calculate liquidation amount with fee
        uint256 liquidationAmount = loan.repaymentAmount;
        
        // Transfer liquidation amount from liquidator to this contract
        IERC20 stablecoin = IERC20(stablecoinAddress);
        bool transferSuccess = stablecoin.transferFrom(msg.sender, address(this), liquidationAmount);
        require(transferSuccess, "Transfer from liquidator failed");
        
        // Approve lending pool to take the repayment
        bool approveSuccess = stablecoin.approve(gemLendingPoolAddress, liquidationAmount);
        require(approveSuccess, "Approval to lending pool failed");
        
        // Notify lending pool of repayment
        IGemLendingPool(gemLendingPoolAddress).receiveRepayment(loan.borrower, liquidationAmount);
        
        // Transfer the collateral to the liquidator
        IRwaGemNFT(rwaGemNftAddress).transferLiquidatedAsset(
            loan.collateralId, 
            msg.sender, 
            liquidationAmount
        );
        
        // Mark loan as liquidated
        loan.isLiquidated = true;
        
        // Remove loan from active liquidations
        _removeLoanFromLiquidation(loanId);
        
        // Update liquidator's reputation score
        registry.updateReputationScore(msg.sender, 5);
        
        // Update borrower's reputation score (negative)
        registry.updateReputationScore(loan.borrower, -10);
        
        emit LoanLiquidated(loanId, msg.sender, liquidationAmount);
    }
    
    /**
     * @notice Check the health of a loan
     * @param loanId The ID of the loan to check
     * @return healthFactor The health factor of the loan
     */
    function checkLoanHealth(uint256 loanId) external returns (uint256 healthFactor) {
        Loan storage loan = loans[loanId];
        
        require(!loan.isRepaid, "Loan already repaid");
        require(!loan.isLiquidated, "Loan already liquidated");
        
        // Check if evaluation is due
        if (block.timestamp > lastEvaluationTime[loanId] + EVALUATION_INTERVAL) {
            // Request collateral revaluation
            ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
            uint256 newCollateralValue = oracle.getCollateralValue(loan.collateralId);
            
            lastEvaluationTime[loanId] = block.timestamp;
            
            emit CollateralRevaluationTriggered(loanId, newCollateralValue);
            
            // Calculate health factor
            healthFactor = oracle.getHealthFactor(loan.collateralId, loan.repaymentAmount);
            
            // If health factor is below threshold or loan is past due, mark for liquidation
            if (healthFactor < HEALTH_FACTOR_THRESHOLD || block.timestamp > loan.repaymentDue) {
                if (!loan.isLiquidationActive) {
                    loan.isLiquidationActive = true;
                    activeLiquidations.push(loanId);
                    liquidationIndexInArray[loanId] = activeLiquidations.length - 1;
                    
                    emit LiquidationActivated(loanId, loan.repaymentAmount, newCollateralValue);
                }
            }
        } else {
            // Use oracle to get health factor
            healthFactor = ICollateralOracle(collateralOracleAddress).getHealthFactor(loan.collateralId, loan.repaymentAmount);
        }
        
        return healthFactor;
    }
    
    /**
     * @notice Check if a loan is healthy
     * @param loanId The ID of the loan to check
     * @return True if the loan is healthy
     */
    function isLoanHealthy(uint256 loanId) external returns (bool) {
        Loan storage loan = loans[loanId];
        
        if (loan.isRepaid || loan.isLiquidated) {
            return true;
        }
        
        // Check if loan is past due
        if (block.timestamp > loan.repaymentDue) {
            return false;
        }
        
        // Use oracle to check if loan is healthy
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        return oracle.isLoanHealthy(loan.collateralId, loan.repaymentAmount);
    }
    
    /**
     * @notice Get all active liquidations
     * @return Array of loan IDs that are available for liquidation
     */
    function getActiveLiquidations() external view returns (uint256[] memory) {
        return activeLiquidations;
    }
    
    /**
     * @notice Set the interest rate parameters
     * @param _baseBorrowRate The base borrow rate (annual, in percentage)
     * @param _maxBorrowRate The maximum borrow rate (annual, in percentage)
     * @param _baseUtilizationRate The utilization rate threshold (in percentage)
     */
    function setInterestRateParams(
        uint256 _baseBorrowRate,
        uint256 _maxBorrowRate,
        uint256 _baseUtilizationRate
    ) external onlyOwner {
        require(_baseBorrowRate < _maxBorrowRate, "Base rate must be less than max rate");
        require(_baseUtilizationRate <= 100, "Utilization rate must be <= 100%");
        
        baseBorrowRate = _baseBorrowRate;
        maxBorrowRate = _maxBorrowRate;
        baseUtilizationRate = _baseUtilizationRate;
        
        emit InterestRateUpdated(baseBorrowRate, maxBorrowRate, baseUtilizationRate);
    }
    
    /**
     * @notice Calculate the interest rate for a loan based on user reputation
     * @param userReputation The reputation score of the user
     * @return interestRate The annual interest rate in percentage
     */
    function calculateInterestRate(uint256 userReputation) public view returns (uint256) {
        // Base rate is adjusted downward based on reputation
        // Higher reputation means lower interest rate
        if (userReputation >= 500) {
            return baseBorrowRate;
        } else if (userReputation >= 300) {
            return baseBorrowRate + 1;
        } else if (userReputation >= 100) {
            return baseBorrowRate + 2;
        } else {
            return baseBorrowRate + 3;
        }
    }
    
    /**
     * @notice Remove a loan from the active liquidations array
     * @param loanId The ID of the loan to remove
     */
    function _removeLoanFromLiquidation(uint256 loanId) internal {
        if (!loans[loanId].isLiquidationActive) return;
        
        uint256 index = liquidationIndexInArray[loanId];
        uint256 lastIndex = activeLiquidations.length - 1;
        
        // If this is not the last element, move the last element to this position
        if (index != lastIndex) {
            uint256 lastLoanId = activeLiquidations[lastIndex];
            activeLiquidations[index] = lastLoanId;
            liquidationIndexInArray[lastLoanId] = index;
        }
        
        // Pop the last element
        activeLiquidations.pop();
        
        // Clear the mapping
        delete liquidationIndexInArray[loanId];
        
        // Mark as no longer in liquidation
        loans[loanId].isLiquidationActive = false;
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
