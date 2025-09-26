// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {UserRegistry} from "./UserRegistry.sol";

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
    function isLoanHealthy(uint256 collateralId, uint256 loanAmount) external returns (bool);
}

interface IGemLoanVault {
    function loans(uint256 loanId) external view returns (
        address borrower,
        uint256 loanAmount,
        uint256 collateralId,
        uint256 repaymentAmount,
        uint256 repaymentDue,
        bool isRepaid,
        bool isLiquidated,
        bool isLiquidationActive
    );
    function checkLoanHealth(uint256 loanId) external returns (uint256);
    function liquidateLoan(uint256 loanId) external;
    function getActiveLiquidations() external view returns (uint256[] memory);
}

interface IRwaGemNFT {
    function assetData(uint256 tokenId) external view returns (
        uint8 assetType,
        uint256 weight,
        uint256 purity,
        string memory certificate,
        string memory physicalAttributes,
        bytes memory assetDocumentHash,
        bool isCollateralized,
        address loanVaultAddress
    );
    function transferFrom(address from, address to, uint256 tokenId) external;
    function ownerOf(uint256 tokenId) external view returns (address);
}

/**
 * @title GemLiquidationManager
 * @dev Manages the liquidation process for gem-backed loans
 */
contract GemLiquidationManager is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;
    
    address public immutable gemLoanVaultAddress;
    address public immutable collateralOracleAddress;
    address public immutable rwaGemNftAddress;
    address public immutable stablecoinAddress;
    address public immutable userRegistryAddress;

    uint256 public constant HEALTH_CHECK_INTERVAL = 1 days;
    uint256 public lastGlobalHealthCheck;
    
    // Liquidation marketplace parameters
    struct LiquidationOffer {
        uint256 loanId;
        uint256 collateralId;
        uint256 repaymentAmount;
        uint256 collateralValue;
        uint256 discount; // Discount percentage (e.g., 5 = 5%)
        uint256 expiryTime;
        bool isActive;
    }
    
    mapping(uint256 => LiquidationOffer) public liquidationOffers;
    uint256[] public activeOfferIds;

    event GlobalHealthCheckTriggered(uint256 timestamp, uint256 loansChecked);
    event LiquidationOfferCreated(uint256 indexed loanId, uint256 indexed collateralId, uint256 repaymentAmount, uint256 collateralValue, uint256 discount);
    event LiquidationOfferExpired(uint256 indexed loanId);
    event LiquidationExecuted(uint256 indexed loanId, address indexed liquidator, uint256 repaymentAmount);
    event LiquidationDiscountUpdated(uint256 newDiscount);

    constructor(
        address _gemLoanVaultAddress,
        address _collateralOracleAddress,
        address _rwaGemNftAddress,
        address _stablecoinAddress,
        address _userRegistryAddress,
        address initialOwner
    ) Ownable(initialOwner) {
        gemLoanVaultAddress = _gemLoanVaultAddress;
        collateralOracleAddress = _collateralOracleAddress;
        rwaGemNftAddress = _rwaGemNftAddress;
        stablecoinAddress = _stablecoinAddress;
        userRegistryAddress = _userRegistryAddress;
        
        lastGlobalHealthCheck = block.timestamp;
    }

    /**
     * @notice Trigger a global health check of all active loans
     * @param maxLoans Maximum number of loans to check in one transaction
     * @return loansChecked The number of loans that were checked
     */
    function triggerGlobalHealthCheck(uint256 maxLoans) external returns (uint256 loansChecked) {
        require(block.timestamp >= lastGlobalHealthCheck + HEALTH_CHECK_INTERVAL, "Too soon for global check");
        
        IGemLoanVault loanVault = IGemLoanVault(gemLoanVaultAddress);
        uint256[] memory activeLiquidations = loanVault.getActiveLiquidations();
        
        // Update only if there are liquidations
        if (activeLiquidations.length > 0) {
            uint256 loansToCheck = activeLiquidations.length < maxLoans ? activeLiquidations.length : maxLoans;
            
            for (uint256 i = 0; i < loansToCheck; i++) {
                uint256 loanId = activeLiquidations[i];
                createLiquidationOffer(loanId);
            }
            
            loansChecked = loansToCheck;
        }
        
        lastGlobalHealthCheck = block.timestamp;
        emit GlobalHealthCheckTriggered(block.timestamp, loansChecked);
        
        return loansChecked;
    }

    /**
     * @notice Create a liquidation offer for an unhealthy loan
     * @param loanId ID of the loan to create an offer for
     */
    function createLiquidationOffer(uint256 loanId) public nonReentrant {
        IGemLoanVault loanVault = IGemLoanVault(gemLoanVaultAddress);
        
        // Check if loan is in active liquidation
        (
            address borrower,
            ,
            uint256 collateralId,
            uint256 repaymentAmount,
            ,
            bool isRepaid,
            bool isLiquidated,
            bool isLiquidationActive
        ) = loanVault.loans(loanId);
        
        require(!isRepaid && !isLiquidated && isLiquidationActive, "Loan not available for liquidation");
        
        // Get collateral value from oracle
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        uint256 collateralValue = oracle.getCollateralValue(collateralId);
        
        // Create liquidation offer with a 5% discount
        uint256 discountedAmount = repaymentAmount * 95 / 100;
        
        liquidationOffers[loanId] = LiquidationOffer({
            loanId: loanId,
            collateralId: collateralId,
            repaymentAmount: repaymentAmount,
            collateralValue: collateralValue,
            discount: 5,
            expiryTime: block.timestamp + 7 days,
            isActive: true
        });
        
        // Add to active offers
        activeOfferIds.push(loanId);
        
        emit LiquidationOfferCreated(loanId, collateralId, repaymentAmount, collateralValue, 5);
    }

    /**
     * @notice Execute a liquidation by repaying the loan and claiming the collateral
     * @param loanId ID of the loan to liquidate
     */
    function executeLiquidation(uint256 loanId) external nonReentrant {
        LiquidationOffer storage offer = liquidationOffers[loanId];
        require(offer.isActive, "Offer not active");
        require(block.timestamp <= offer.expiryTime, "Offer expired");
        
        // Check if user is registered
        UserRegistry registry = UserRegistry(userRegistryAddress);
        require(registry.isRegistered(msg.sender), "Not registered");
        
        // Calculate discounted repayment amount
        uint256 discountedAmount = offer.repaymentAmount * (100 - offer.discount) / 100;
        
        // Transfer repayment amount from liquidator
        IERC20 stablecoin = IERC20(stablecoinAddress);
        bool transferSuccess = stablecoin.transferFrom(msg.sender, address(this), discountedAmount);
        require(transferSuccess, "Transfer from liquidator failed");
        
        // Forward to loan vault for liquidation
        bool approveSuccess = stablecoin.approve(gemLoanVaultAddress, discountedAmount);
        require(approveSuccess, "Approval to loan vault failed");
        IGemLoanVault(gemLoanVaultAddress).liquidateLoan(loanId);
        
        // Mark offer as inactive
        offer.isActive = false;
        
        // Update liquidator's reputation
        registry.updateReputationScore(msg.sender, 5);
        
        emit LiquidationExecuted(loanId, msg.sender, discountedAmount);
    }

    /**
     * @notice Remove expired liquidation offers
     * @param maxOffers Maximum number of offers to process
     */
    function cleanupExpiredOffers(uint256 maxOffers) external {
        uint256 count = 0;
        uint256 i = 0;
        
        while (i < activeOfferIds.length && count < maxOffers) {
            uint256 loanId = activeOfferIds[i];
            LiquidationOffer storage offer = liquidationOffers[loanId];
            
            if (!offer.isActive || block.timestamp > offer.expiryTime) {
                // Remove from active offers by swapping with the last element
                uint256 lastIndex = activeOfferIds.length - 1;
                if (i != lastIndex) {
                    activeOfferIds[i] = activeOfferIds[lastIndex];
                }
                activeOfferIds.pop();
                
                // Mark as inactive
                offer.isActive = false;
                
                emit LiquidationOfferExpired(loanId);
                count++;
            } else {
                i++;
            }
        }
    }

    /**
     * @notice Get all active liquidation offers
     * @return Array of active loan IDs available for liquidation
     */
    function getActiveOffers() external view returns (uint256[] memory) {
        return activeOfferIds;
    }

    /**
     * @notice Get details of a liquidation offer
     * @param loanId ID of the loan
     * @return Full details of the liquidation offer
     */
    function getOfferDetails(uint256 loanId) external view returns (LiquidationOffer memory) {
        return liquidationOffers[loanId];
    }
}
