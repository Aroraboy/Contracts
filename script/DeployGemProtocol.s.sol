// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Script, console} from "forge-std/Script.sol";
import {UserRegistry} from "../src/Gems/UserRegistry.sol";
import {RwaGemNFT} from "../src/Gems/RwaGemNFT.sol";
import {CollateralOracle} from "../src/Gems/CollateralOracle.sol";
import {GemLendingPool} from "../src/Gems/GemLendingPool.sol";
import {GemLoanVault} from "../src/Gems/GemLoanVault.sol";
import {GemLiquidationManager} from "../src/Gems/GemLiquidationManager.sol";
import {GemProtocolRegistry} from "../src/Gems/GemProtocolRegistry.sol";
import {GemStablecoin} from "../src/Gems/GemStablecoin.sol";
import {PriceFeedMock} from "../src/Gems/PriceFeedMock.sol";

/**
 * @title DeployGemProtocol
 * @dev Script to deploy the Gems RWA protocol contracts
 */
contract DeployGemProtocol is Script {
    function run() external {
        uint256 deployerPrivateKey = vm.envUint("PRIVATE_KEY");
        vm.startBroadcast(deployerPrivateKey);
        
        address deployer = vm.addr(deployerPrivateKey);

        // Deploy protocol registry first
        GemProtocolRegistry registry = new GemProtocolRegistry(deployer);
        
        // Deploy stablecoin
        GemStablecoin stablecoin = new GemStablecoin(deployer);
        
        // Deploy user registry
        UserRegistry userRegistry = new UserRegistry(deployer);
        
        // Deploy RWA NFT contract
        RwaGemNFT rwaGemNft = new RwaGemNFT("GemRWA", "GRWA", address(userRegistry), deployer);
        
        // Deploy price feed mocks
        // Gold price in USD with 8 decimals ($1850 per troy oz)
        PriceFeedMock goldPriceFeed = new PriceFeedMock(185000000000, 8, "Gold / USD");
        
        // Silver price in USD with 8 decimals ($25 per troy oz)
        PriceFeedMock silverPriceFeed = new PriceFeedMock(2500000000, 8, "Silver / USD");
        
        // Diamond price in USD with 8 decimals ($10000 per carat)
        PriceFeedMock diamondPriceFeed = new PriceFeedMock(1000000000000, 8, "Diamond / USD");
        
        // Deploy collateral oracle
        CollateralOracle collateralOracle = new CollateralOracle(
            address(userRegistry),
            address(rwaGemNft),
            deployer
        );
        
        // Configure price feeds
        collateralOracle.setPriceFeed(RwaGemNFT.AssetType.GOLD, address(goldPriceFeed));
        collateralOracle.setPriceFeed(RwaGemNFT.AssetType.SILVER, address(silverPriceFeed));
        collateralOracle.setPriceFeed(RwaGemNFT.AssetType.DIAMOND, address(diamondPriceFeed));
        
        // Configure quality multipliers for Gold (24K = 10000, 22K = 9166, 18K = 7500)
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.GOLD, 24, 10000);
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.GOLD, 22, 9166);
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.GOLD, 18, 7500);
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.GOLD, 14, 5833);
        
        // Configure quality multipliers for Silver (999 = 10000, 925 = 9250)
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.SILVER, 999, 10000);
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.SILVER, 925, 9250);
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.SILVER, 800, 8000);
        
        // Configure quality multipliers for Diamonds based on color and clarity
        // Example: D/IF (top color, internally flawless) = 15000 (1.5x premium)
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.DIAMOND, 1, 15000); // D/IF
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.DIAMOND, 2, 12000); // E/VVS
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.DIAMOND, 3, 10000); // G/VS (standard)
        collateralOracle.setQualityMultiplier(RwaGemNFT.AssetType.DIAMOND, 4, 8000);  // I/SI
        
        // Create the loan vault (placeholder, will initialize later)
        GemLoanVault loanVault = new GemLoanVault(
            address(0),  // Placeholder, will set correctly after deployment
            address(0),  // Placeholder, will set correctly after deployment
            address(0),  // Placeholder, will set correctly after deployment
            address(0),  // Placeholder, will set correctly after deployment
            address(0),  // Placeholder, will set correctly after deployment
            deployer
        );
        
        // Deploy lending pool
        GemLendingPool lendingPool = new GemLendingPool(
            address(stablecoin),
            address(loanVault),
            address(userRegistry),
            deployer
        );
        
        // Deploy liquidation manager
        GemLiquidationManager liquidationManager = new GemLiquidationManager(
            address(loanVault),
            address(collateralOracle),
            address(rwaGemNft),
            address(stablecoin),
            address(userRegistry),
            deployer
        );
        
        // Deploy new loan vault with correct addresses
        loanVault = new GemLoanVault(
            address(rwaGemNft),
            address(stablecoin),
            address(userRegistry),
            address(collateralOracle),
            address(lendingPool),
            deployer
        );
        
        // Approve loan vault to handle NFT collateral
        rwaGemNft.setLoanVaultApproval(address(loanVault), true);
        
        // Register all contracts in the protocol registry
        registry.setContractAddress("UserRegistry", address(userRegistry));
        registry.setContractAddress("RwaGemNft", address(rwaGemNft));
        registry.setContractAddress("CollateralOracle", address(collateralOracle));
        registry.setContractAddress("GemLendingPool", address(lendingPool));
        registry.setContractAddress("GemLoanVault", address(loanVault));
        registry.setContractAddress("Stablecoin", address(stablecoin));
        
        vm.stopBroadcast();
        
        // Log deployed contract addresses
        console.log("GemProtocolRegistry deployed at:", address(registry));
        console.log("UserRegistry deployed at:", address(userRegistry));
        console.log("RwaGemNFT deployed at:", address(rwaGemNft));
        console.log("CollateralOracle deployed at:", address(collateralOracle));
        console.log("GemLendingPool deployed at:", address(lendingPool));
        console.log("GemLoanVault deployed at:", address(loanVault));
        console.log("GemLiquidationManager deployed at:", address(liquidationManager));
        console.log("GemStablecoin deployed at:", address(stablecoin));
    }
}
