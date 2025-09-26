// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {AggregatorV3Interface} from "@chainlink/contracts/src/v0.8/shared/interfaces/AggregatorV3Interface.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {RwaGemNFT} from "./RwaGemNFT.sol";

interface IERC721 {
    function ownerOf(uint256 tokenId) external view returns (address);
}

/**
 * @title CollateralOracle
 * @dev Manages the valuation of RWA Gem NFTs using price feeds and asset characteristics
 */
contract CollateralOracle is Ownable, ReentrancyGuard {
    
    address public immutable userRegistryAddress;
    address public immutable rwaGemNftAddress;

    // Price feed contracts for different assets
    AggregatorV3Interface public goldPriceFeed;
    AggregatorV3Interface public silverPriceFeed;
    AggregatorV3Interface public diamondPriceFeed;

    // Price multipliers for different qualities
    mapping(uint256 => uint256) public diamondQualityMultipliers; // Maps purity to price multiplier
    mapping(uint256 => uint256) public goldQualityMultipliers;    // Maps purity to price multiplier
    mapping(uint256 => uint256) public silverQualityMultipliers;  // Maps purity to price multiplier

    // Mappings for storing official valuations
    mapping(uint256 => uint256) public officialValuations;
    mapping(uint256 => uint256) public lastEvaluationTime;

    // Constants for health factor calculation
    uint256 public constant HEALTH_FACTOR_DENOMINATOR = 100; // Health factor is expressed as percentage
    uint256 public constant HEALTH_FACTOR_THRESHOLD = 100; // Below 100% (1.0) is unhealthy
    uint256 public constant MAX_LTV = 70; // Maximum loan-to-value ratio (70%)
    uint256 public constant EVALUATION_INTERVAL = 1 days; // Re-evaluate every day

    // Events
    event AssetValuated(uint256 indexed tokenId, uint256 value);
    event PriceFeedUpdated(RwaGemNFT.AssetType indexed assetType, address newPriceFeed);
    event QualityMultiplierUpdated(RwaGemNFT.AssetType indexed assetType, uint256 purity, uint256 multiplier);

    constructor(
        address _userRegistryAddress,
        address _rwaGemNftAddress,
        address initialOwner
    ) Ownable(initialOwner) {
        userRegistryAddress = _userRegistryAddress;
        rwaGemNftAddress = _rwaGemNftAddress;
    }
    
    /**
     * @notice Set the price feed address for a specific asset type
     * @param assetType The type of asset
     * @param priceFeedAddress The address of the Chainlink price feed
     */
    function setPriceFeed(RwaGemNFT.AssetType assetType, address priceFeedAddress) external onlyOwner {
        require(priceFeedAddress != address(0), "Invalid price feed address");
        
        if (assetType == RwaGemNFT.AssetType.GOLD) {
            goldPriceFeed = AggregatorV3Interface(priceFeedAddress);
        } else if (assetType == RwaGemNFT.AssetType.SILVER) {
            silverPriceFeed = AggregatorV3Interface(priceFeedAddress);
        } else if (assetType == RwaGemNFT.AssetType.DIAMOND) {
            diamondPriceFeed = AggregatorV3Interface(priceFeedAddress);
        }
        
        emit PriceFeedUpdated(assetType, priceFeedAddress);
    }
    
    /**
     * @notice Set quality multipliers for different purities
     * @param assetType The type of asset
     * @param purity The purity level
     * @param multiplier The price multiplier (in basis points, e.g. 10000 = 1.0x)
     */
    function setQualityMultiplier(RwaGemNFT.AssetType assetType, uint256 purity, uint256 multiplier) external onlyOwner {
        require(multiplier > 0, "Multiplier must be positive");
        
        if (assetType == RwaGemNFT.AssetType.GOLD) {
            goldQualityMultipliers[purity] = multiplier;
        } else if (assetType == RwaGemNFT.AssetType.SILVER) {
            silverQualityMultipliers[purity] = multiplier;
        } else if (assetType == RwaGemNFT.AssetType.DIAMOND) {
            diamondQualityMultipliers[purity] = multiplier;
        }
        
        emit QualityMultiplierUpdated(assetType, purity, multiplier);
    }

    /**
     * @notice Get the current price of an asset from its price feed
     * @param assetType The type of asset
     * @return price The current price in USD (8 decimals)
     */
    function getCurrentPrice(RwaGemNFT.AssetType assetType) public view returns (uint256 price) {
        AggregatorV3Interface priceFeed;
        
        if (assetType == RwaGemNFT.AssetType.GOLD) {
            priceFeed = goldPriceFeed;
        } else if (assetType == RwaGemNFT.AssetType.SILVER) {
            priceFeed = silverPriceFeed;
        } else if (assetType == RwaGemNFT.AssetType.DIAMOND) {
            priceFeed = diamondPriceFeed;
        } else {
            revert("Unsupported asset type");
        }
        
        require(address(priceFeed) != address(0), "Price feed not configured");
        
        (, int256 answer, , , ) = priceFeed.latestRoundData();
        require(answer > 0, "Invalid price feed answer");
        
        return uint256(answer);
    }
    
    /**
     * @notice Valuate an RWA asset based on its characteristics and current market price
     * @param tokenId The ID of the NFT to valuate
     * @return value The valuation in USD (18 decimals)
     */
    function valuateAsset(uint256 tokenId) public nonReentrant returns (uint256) {
        RwaGemNFT nft = RwaGemNFT(rwaGemNftAddress);
        
        // Get asset data
        (
            RwaGemNFT.AssetType assetType,
            uint256 weight,
            uint256 purity,
            ,
            ,
            ,
            ,
        ) = nft.assetData(tokenId);
        
        // Get current price for the asset type
        uint256 basePrice = getCurrentPrice(assetType);
        
        // Get quality multiplier
        uint256 qualityMultiplier = 10000; // Default 1.0x
        if (assetType == RwaGemNFT.AssetType.GOLD) {
            qualityMultiplier = goldQualityMultipliers[purity];
        } else if (assetType == RwaGemNFT.AssetType.SILVER) {
            qualityMultiplier = silverQualityMultipliers[purity];
        } else if (assetType == RwaGemNFT.AssetType.DIAMOND) {
            qualityMultiplier = diamondQualityMultipliers[purity];
        }
        
        // If no multiplier is set, use default
        if (qualityMultiplier == 0) {
            qualityMultiplier = 10000; // Default 1.0x
        }
        
        // Calculate value: basePrice * weight * qualityMultiplier
        // basePrice is in USD with 8 decimals
        // weight is in raw units
        // qualityMultiplier is in basis points (10000 = 1.0x)
        uint256 value = (basePrice * weight * qualityMultiplier) / 10000;
        
        // Convert to 18 decimals (from 8)
        value = value * 10**10;
        
        // Update valuations
        officialValuations[tokenId] = value;
        lastEvaluationTime[tokenId] = block.timestamp;
        
        emit AssetValuated(tokenId, value);
        
        return value;
    }
    
    /**
     * @notice Get the value of a collateral asset, revaluating if necessary
     * @param collateralId The ID of the NFT
     * @return The valuation in USD (18 decimals)
     */
    function getCollateralValue(uint256 collateralId) external returns (uint256) {
        if (block.timestamp > lastEvaluationTime[collateralId] + EVALUATION_INTERVAL) {
            return valuateAsset(collateralId);
        }
        return officialValuations[collateralId];
    }
    
    /**
     * @notice Calculate the health factor of a loan
     * @param collateralId The ID of the collateral NFT
     * @param loanAmount The current loan amount including interest
     * @return The health factor (100 = 100% = 1.0)
     */
    function getHealthFactor(uint256 collateralId, uint256 loanAmount) external returns (uint256) {
        if (loanAmount == 0) return type(uint256).max; // No loan, perfectly healthy
        
        uint256 collateralValue;
        
        // Re-evaluate if necessary
        if (block.timestamp > lastEvaluationTime[collateralId] + EVALUATION_INTERVAL) {
            collateralValue = valuateAsset(collateralId);
        } else {
            collateralValue = officialValuations[collateralId];
        }
        
        // Health factor = (collateral value / loan amount) * 100
        return (collateralValue * HEALTH_FACTOR_DENOMINATOR) / loanAmount;
    }
    
    /**
     * @notice Force a revaluation of a collateral asset
     * @param collateralId The ID of the NFT
     */
    function requestCollateralRevaluation(uint256 collateralId) external {
        valuateAsset(collateralId);
    }
    
    /**
     * @notice Check if a loan is healthy
     * @param collateralId The ID of the collateral NFT
     * @param loanAmount The current loan amount including interest
     * @return True if the health factor is above the threshold
     */
    function isLoanHealthy(uint256 collateralId, uint256 loanAmount) external returns (bool) {
        uint256 healthFactor = this.getHealthFactor(collateralId, loanAmount);
        return healthFactor >= HEALTH_FACTOR_THRESHOLD;
    }
    
    /**
     * @notice Calculate the maximum loan amount for a collateral
     * @param collateralId The ID of the NFT
     * @return The maximum loan amount in stablecoins
     */
    function getMaxLoanAmount(uint256 collateralId) external returns (uint256) {
        uint256 collateralValue;
        
        // Re-evaluate if necessary
        if (block.timestamp > lastEvaluationTime[collateralId] + EVALUATION_INTERVAL) {
            collateralValue = valuateAsset(collateralId);
        } else {
            collateralValue = officialValuations[collateralId];
        }
        
        // Max loan is collateral value * LTV
        return (collateralValue * MAX_LTV) / 100;
    }
}
