// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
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
    function isLoanHealthy(uint256 collateralId, uint256 loanAmount) external view returns (bool);
}

interface IRwaNFT {
    function transferFrom(address from, address to, uint256 tokenId) external;
    function releaseCollateral(uint256 tokenId, address to) external;
    function transferLiquidatedAsset(uint256 tokenId, address to, uint256 liquidationPrice) external;
    function ownerOf(uint256 tokenId) external view returns (address);
    function isLiquidatedAsset(uint256 tokenId) external view returns (bool);
}

interface ILoanVault {
    function getLoanById(uint256 loanId) external view returns (
        address borrower,
        uint256 loanAmount,
        uint256 collateralId,
        uint256 repaymentAmount,
        uint256 repaymentDue,
        bool isRepaid,
        bool isLiquidated,
        bool isLiquidationActive
    );
    function isEvaluationDue(uint256 loanId) external view returns (bool);
    function getLoanHealthFactor(uint256 loanId) external view returns (uint256);
    function isLoanHealthy(uint256 loanId) external view returns (bool);
    function batchCheckLoansHealth(uint256 batchSize, uint256 startId) external returns (uint256);
    function executeLiquidation(uint256 loanId) external;
    function getActiveLiquidations() external view returns (uint256[] memory);
}

interface IIdentityAndReputation {
    function updateReputationScore(address user, int256 change) external;
}

/**
 * @title LiquidationManager
 * @dev Manages the liquidation process for RWA loans, including scheduled health checks,
 * liquidation auctions, and distribution of proceeds.
 */
contract LiquidationManager is Ownable, ReentrancyGuard {
    using SafeERC20 for IERC20;
    
    address public immutable loanVaultAddress;
    address public immutable collateralOracleAddress;
    address public immutable rwaNftAddress;
    address public immutable stablecoinAddress;
    address public immutable userRegistryAddress;
    address public immutable identityAndReputationAddress;

    uint256 public constant HEALTH_FACTOR_THRESHOLD = 100; // 100% is the minimum healthy level
    uint256 public constant LIQUIDATION_FEE_PERCENTAGE = 5; // 5% fee for liquidators
    uint256 public constant MONITORING_REWARD = 1e18; // 1 token reward for monitoring
    uint256 public constant HEALTH_CHECK_INTERVAL = 1 days; // Check loan health daily
    uint256 public lastGlobalHealthCheck; // Timestamp of the last global health check
    
    struct LiquidationAuction {
        uint256 loanId;
        uint256 collateralId;
        uint256 startPrice;
        uint256 currentPrice;
        uint256 endTime;
        address highestBidder;
        uint256 highestBid;
        bool isActive;
        bool isCompleted;
    }
    
    uint256 public auctionCounter;
    mapping(uint256 => LiquidationAuction) public auctions;
    
    event HealthCheckScheduled(uint256 timestamp);
    event UnhealthyLoanIdentified(uint256 indexed loanId, uint256 healthFactor);
    event LiquidationAuctionStarted(
        uint256 indexed auctionId, 
        uint256 indexed loanId, 
        uint256 indexed collateralId,
        uint256 startPrice,
        uint256 endTime
    );
    event GlobalHealthCheckCompleted(uint256 loansChecked, uint256 unhealthyLoansFound);
    event UnhealthyLoansProcessed(uint256 processedCount, bool auctionsStarted);
    event LiquidationBidPlaced(
        uint256 indexed auctionId, 
        address indexed bidder, 
        uint256 bidAmount
    );
    event LiquidationAuctionCompleted(
        uint256 indexed auctionId,
        uint256 indexed loanId,
        address indexed winner,
        uint256 winningBid
    );
    event RewardPaid(address indexed monitor, uint256 amount);
    
    constructor(
        address _loanVaultAddress,
        address _collateralOracleAddress,
        address _rwaNftAddress,
        address _stablecoinAddress,
        address _userRegistryAddress,
        address _identityAndReputationAddress,
        address initialOwner
    ) Ownable(initialOwner) {
        loanVaultAddress = _loanVaultAddress;
        collateralOracleAddress = _collateralOracleAddress;
        rwaNftAddress = _rwaNftAddress;
        stablecoinAddress = _stablecoinAddress;
        userRegistryAddress = _userRegistryAddress;
        identityAndReputationAddress = _identityAndReputationAddress;
        lastGlobalHealthCheck = block.timestamp;
    }
    
    /**
     * @notice Schedule a health check for loans
     * @param _batchSize Number of loans to check in this batch
     * @param _startId The loan ID to start from
     * @return nextStartId The next loan ID to start checking from
     */
    function scheduleHealthCheck(uint256 _batchSize, uint256 _startId) external returns (uint256) {
        require(_batchSize > 0, "Invalid batch size");
        
        ILoanVault loanVault = ILoanVault(loanVaultAddress);
        uint256 nextStartId = loanVault.batchCheckLoansHealth(_batchSize, _startId);
        
        // If health check found issues, reward the caller
        if (nextStartId > 0) {
            IERC20(stablecoinAddress).transfer(msg.sender, MONITORING_REWARD);
            emit RewardPaid(msg.sender, MONITORING_REWARD);
        }
        
        emit HealthCheckScheduled(block.timestamp);
        return nextStartId;
    }
    
    /**
     * @notice Process newly unhealthy loans by automatically starting liquidation auctions
     * @param _startAuctions Whether to automatically start auctions for unhealthy loans
     * @return processedCount Number of unhealthy loans processed
     */
    function processUnhealthyLoans(bool _startAuctions) external returns (uint256 processedCount) {
        ILoanVault loanVault = ILoanVault(loanVaultAddress);
        uint256[] memory liquidations = loanVault.getActiveLiquidations();
        
        processedCount = 0;
        
        for (uint256 i = 0; i < liquidations.length; i++) {
            uint256 loanId = liquidations[i];
            
            // Get loan details
            (,, uint256 collateralId, uint256 repaymentAmount,,,, bool isLiquidationActive) = 
                loanVault.getLoanById(loanId);
            
            if (isLiquidationActive) {
                // Get health factor for event
                uint256 healthFactor = loanVault.getLoanHealthFactor(loanId);
                
                emit UnhealthyLoanIdentified(loanId, healthFactor);
                processedCount++;
                
                // Optionally start the auction
                if (_startAuctions) {
                    // Check if the collateral has sufficient value
                    ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
                    uint256 collateralValue = oracle.getCollateralValue(collateralId);
                    
                    if (collateralValue > repaymentAmount && healthFactor < HEALTH_FACTOR_THRESHOLD) {
                        this.startLiquidationAuction(loanId);
                    }
                }
            }
        }
        
        return processedCount;
    }
    
    /**
     * @notice Start a liquidation auction for an unhealthy loan
     * @param _loanId The ID of the loan to liquidate
     */
    function startLiquidationAuction(uint256 _loanId) external nonReentrant {
        ILoanVault loanVault = ILoanVault(loanVaultAddress);
        
        // Get loan details
        (
            ,  // borrower
            ,  // loanAmount
            uint256 collateralId,
            uint256 repaymentAmount,
            ,  // repaymentDue
            bool isRepaid,
            bool isLiquidated,
            bool isLiquidationActive
        ) = loanVault.getLoanById(_loanId);
        
        // Verify loan is eligible for liquidation
        require(!isRepaid && !isLiquidated, "Loan not active");
        require(isLiquidationActive, "Loan not marked for liquidation");
        
        // Get current collateral value
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        uint256 collateralValue = oracle.getCollateralValue(collateralId);
        
        // Request a fresh valuation before starting the auction
        oracle.requestCollateralRevaluation(collateralId);
        
        // Ensure collateral still has value
        require(collateralValue > repaymentAmount, "Collateral value too low");
        
        // Create new auction
        auctionCounter++;
        auctions[auctionCounter] = LiquidationAuction({
            loanId: _loanId,
            collateralId: collateralId,
            startPrice: repaymentAmount,
            currentPrice: repaymentAmount,
            endTime: block.timestamp + 3 days,
            highestBidder: address(0),
            highestBid: 0,
            isActive: true,
            isCompleted: false
        });
        
        emit LiquidationAuctionStarted(
            auctionCounter,
            _loanId,
            collateralId,
            repaymentAmount,
            block.timestamp + 3 days
        );
    }
    
    /**
     * @notice Place a bid in a liquidation auction
     * @param _auctionId The ID of the auction
     * @param _bidAmount The amount to bid
     */
    function placeBid(uint256 _auctionId, uint256 _bidAmount) external nonReentrant {
        LiquidationAuction storage auction = auctions[_auctionId];
        
        // Check auction state
        require(auction.isActive, "Auction not active");
        require(!auction.isCompleted, "Auction already completed");
        require(block.timestamp < auction.endTime, "Auction ended");
        
        // Check bid amount
        require(_bidAmount > auction.currentPrice, "Bid too low");
        
        // Check that bidder is registered
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        require(userRegistry.isRegistered(msg.sender), "Bidder not registered");
        
        // If there was a previous bid, return funds
        if (auction.highestBidder != address(0)) {
            IERC20(stablecoinAddress).transfer(auction.highestBidder, auction.highestBid);
        }
        
        // Transfer funds from bidder to contract
        IERC20(stablecoinAddress).transferFrom(msg.sender, address(this), _bidAmount);
        
        // Update auction
        auction.highestBidder = msg.sender;
        auction.highestBid = _bidAmount;
        auction.currentPrice = _bidAmount;
        
        // Extend auction if bid is placed in last 30 minutes
        if (auction.endTime - block.timestamp < 30 minutes) {
            auction.endTime = block.timestamp + 30 minutes;
        }
        
        emit LiquidationBidPlaced(_auctionId, msg.sender, _bidAmount);
    }
    
    /**
     * @notice Finalize an auction after it has ended
     * @param _auctionId The ID of the auction to finalize
     */
    function finalizeAuction(uint256 _auctionId) external nonReentrant {
        LiquidationAuction storage auction = auctions[_auctionId];
        
        // Check auction state
        require(auction.isActive, "Auction not active");
        require(!auction.isCompleted, "Auction already completed");
        require(block.timestamp >= auction.endTime, "Auction still running");
        
        // Get loan details
        ILoanVault loanVault = ILoanVault(loanVaultAddress);
        (
            address borrower,
            ,  // loanAmount
            ,  // collateralId
            uint256 repaymentAmount,
            ,  // repaymentDue
            ,  // isRepaid
            ,  // isLiquidated
            // isLiquidationActive
        ) = loanVault.getLoanById(auction.loanId);
        
        // If there was a successful bid
        if (auction.highestBidder != address(0)) {
            // Calculate liquidator fee
            uint256 liquidatorFee = (auction.highestBid * LIQUIDATION_FEE_PERCENTAGE) / 100;
            uint256 borrowerAmount = 0;
            
            // If bid covers repayment plus fee, send excess to borrower
            if (auction.highestBid > repaymentAmount + liquidatorFee) {
                borrowerAmount = auction.highestBid - repaymentAmount - liquidatorFee;
                IERC20(stablecoinAddress).transfer(borrower, borrowerAmount);
            }
            
            // Complete the liquidation
            loanVault.executeLiquidation(auction.loanId);
            
            // Transfer collateral to the highest bidder using special liquidation transfer
            IRwaNFT rwaNft = IRwaNFT(rwaNftAddress);
            rwaNft.transferLiquidatedAsset(auction.collateralId, auction.highestBidder, auction.highestBid);
            
            // Update reputation scores
            IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
            identityAndReputation.updateReputationScore(borrower, -30);  // Negative for defaulting
            identityAndReputation.updateReputationScore(auction.highestBidder, 10);  // Positive for participating
            identityAndReputation.updateReputationScore(msg.sender, 5);  // Small positive for finalizing
            
            auction.isActive = false;
            auction.isCompleted = true;
            
            emit LiquidationAuctionCompleted(
                _auctionId,
                auction.loanId,
                auction.highestBidder,
                auction.highestBid
            );
        } else {
            // No bidders, cancel auction
            auction.isActive = false;
            auction.isCompleted = true;
        }
    }
    
    /**
     * @notice Get all active auctions
     * @return Array of auction IDs
     */
    function getActiveAuctions() external view returns (uint256[] memory) {
        uint256 count = 0;
        
        // Count active auctions
        for (uint256 i = 1; i <= auctionCounter; i++) {
            if (auctions[i].isActive && !auctions[i].isCompleted) {
                count++;
            }
        }
        
        // Create result array
        uint256[] memory activeAuctions = new uint256[](count);
        uint256 index = 0;
        
        // Fill result array
        for (uint256 i = 1; i <= auctionCounter; i++) {
            if (auctions[i].isActive && !auctions[i].isCompleted) {
                activeAuctions[index] = i;
                index++;
            }
        }
        
        return activeAuctions;
    }
    
    /**
     * @notice Emergency function to cancel an auction
     * @param _auctionId The ID of the auction to cancel
     */
    function cancelAuction(uint256 _auctionId) external onlyOwner {
        LiquidationAuction storage auction = auctions[_auctionId];
        
        require(auction.isActive, "Auction not active");
        require(!auction.isCompleted, "Auction already completed");
        
        // If there was a bid, return funds to highest bidder
        if (auction.highestBidder != address(0)) {
            IERC20(stablecoinAddress).transfer(auction.highestBidder, auction.highestBid);
        }
        
        auction.isActive = false;
        auction.isCompleted = true;
    }
    
    /**
     * @notice Get detailed information about an auction
     * @param _auctionId The auction ID
     * @return loanId The ID of the loan associated with the auction
     * @return collateralId The ID of the collateral NFT
     * @return startPrice The starting price of the auction
     * @return currentPrice The current price of the auction
     * @return endTime The time when the auction ends
     * @return highestBidder The address of the highest bidder
     * @return highestBid The highest bid amount
     * @return isActive Whether the auction is active
     * @return isCompleted Whether the auction is completed
     */
    function getAuctionDetails(uint256 _auctionId) external view returns (
        uint256 loanId,
        uint256 collateralId,
        uint256 startPrice,
        uint256 currentPrice,
        uint256 endTime,
        address highestBidder,
        uint256 highestBid,
        bool isActive,
        bool isCompleted
    ) {
        LiquidationAuction storage auction = auctions[_auctionId];
        
        return (
            auction.loanId,
            auction.collateralId,
            auction.startPrice,
            auction.currentPrice,
            auction.endTime,
            auction.highestBidder,
            auction.highestBid,
            auction.isActive,
            auction.isCompleted
        );
    }
    
    /**
     * @notice Request a re-evaluation of collateral value before starting liquidation
     * @param _collateralId The ID of the collateral to re-evaluate
     */
    function requestCollateralRevaluation(uint256 _collateralId) external {
        ICollateralOracle oracle = ICollateralOracle(collateralOracleAddress);
        oracle.requestCollateralRevaluation(_collateralId);
    }
    
    /**
     * @notice Withdraw protocol fees or rescue funds
     * @param _token Address of the token to withdraw
     * @param _amount Amount to withdraw
     * @param _recipient Address to send the funds to
     */
    function withdrawFunds(address _token, uint256 _amount, address _recipient) external onlyOwner {
        require(_recipient != address(0), "Invalid recipient");
        IERC20(_token).transfer(_recipient, _amount);
    }
    
    // No need to replace this section as we're removing a duplicate function block at the end of the file
}