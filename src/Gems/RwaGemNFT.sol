// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

/**
 * @title RwaGemNFT
 * @dev NFT contract for representing real-world assets like diamonds, gold, and silver
 */
contract RwaGemNFT is ERC721URIStorage, Ownable {
    
    // Asset types
    enum AssetType {
        DIAMOND,
        GOLD,
        SILVER,
        OTHER_GEMS
    }
    
    struct AssetData {
        AssetType assetType;
        uint256 weight;            // Weight in carats or grams (depends on asset type)
        uint256 purity;            // Purity level (e.g., diamond clarity, gold karat)
        string certificate;        // Certificate ID or hash
        string physicalAttributes; // JSON string with attributes like color, cut, clarity for diamonds
        bytes assetDocumentHash;   // Hash of asset documentation
        bool isCollateralized;     // Whether asset is being used as collateral
        address loanVaultAddress;  // Address of loan vault if collateralized
    }

    UserRegistry public immutable userRegistry;
    mapping(uint256 => AssetData) public assetData;
    
    // A private counter to generate unique token IDs safely
    uint256 private _nextTokenId;

    // Mapping to store approved loan vaults that can receive NFTs as collateral
    mapping(address => bool) public approvedLoanVaults;
    
    // Mapping to track if a token was part of a liquidation process
    mapping(uint256 => bool) public wasLiquidated;

    event AssetMinted(address indexed minter, uint256 indexed tokenId, AssetType assetType);
    event AssetCollateralized(uint256 indexed tokenId, address indexed loanVault);
    event AssetReleased(uint256 indexed tokenId, address indexed loanVault);
    event LoanVaultApprovalUpdated(address indexed loanVault, bool isApproved);
    event AssetLiquidated(uint256 indexed tokenId, address indexed newOwner, uint256 liquidationPrice);

    constructor(
        string memory name,
        string memory symbol,
        address _userRegistryAddress,
        address initialOwner
    ) ERC721(name, symbol) Ownable(initialOwner) {
        require(_userRegistryAddress != address(0), "UserRegistry address cannot be zero");
        userRegistry = UserRegistry(_userRegistryAddress);
    }
    
    /**
     * @notice Mint a new RWA gem asset
     * @param to The recipient of the NFT
     * @param assetType Type of the asset (DIAMOND, GOLD, SILVER, OTHER_GEMS)
     * @param weight Weight in carats or grams
     * @param purity Purity level
     * @param certificate Certificate ID or hash
     * @param physicalAttributes JSON string with physical attributes
     * @param assetDocumentHash Hash of asset documentation
     * @param metadataURI URI for the token metadata
     */
    function mintAsset(
        address to, 
        AssetType assetType,
        uint256 weight,
        uint256 purity,
        string memory certificate,
        string memory physicalAttributes,
        bytes memory assetDocumentHash,
        string memory metadataURI
    ) external {
        require(userRegistry.isRegistered(msg.sender), "Caller must be registered");
        require(userRegistry.isRegistered(to), "Recipient must be registered");
        
        // Get new token ID
        uint256 newTokenId = _nextTokenId;
        _nextTokenId++;

        _mint(to, newTokenId);
        _setTokenURI(newTokenId, metadataURI);
        
        assetData[newTokenId] = AssetData({
            assetType: assetType,
            weight: weight,
            purity: purity,
            certificate: certificate,
            physicalAttributes: physicalAttributes,
            assetDocumentHash: assetDocumentHash,
            isCollateralized: false,
            loanVaultAddress: address(0)
        });

        emit AssetMinted(msg.sender, newTokenId, assetType);
    }
    
    /**
     * @notice Approve a loan vault contract to manage collateral
     * @param loanVault Address of the loan vault contract
     * @param isApproved Whether the vault is approved
     */
    function setLoanVaultApproval(address loanVault, bool isApproved) external onlyOwner {
        require(loanVault != address(0), "Invalid loan vault address");
        approvedLoanVaults[loanVault] = isApproved;
        emit LoanVaultApprovalUpdated(loanVault, isApproved);
    }
    
    /**
     * @notice Mark an asset as being used as collateral
     * @param tokenId ID of the token to collateralize
     * @param loanVault Address of the loan vault contract
     */
    function depositAsCollateral(uint256 tokenId, address loanVault) external {
        require(msg.sender == loanVault, "Only approved loan vaults can call this");
        require(approvedLoanVaults[loanVault], "Loan vault not approved");
        require(!assetData[tokenId].isCollateralized, "Already collateralized");
        // Check if token exists by verifying it has an owner
        try this.ownerOf(tokenId) returns (address) {
            // Token exists, continue
        } catch {
            revert("Token doesn't exist");
        }
        
        assetData[tokenId].isCollateralized = true;
        assetData[tokenId].loanVaultAddress = loanVault;
        
        emit AssetCollateralized(tokenId, loanVault);
    }
    
    /**
     * @notice Release an asset from being used as collateral
     * @param tokenId ID of the token to release
     * @param to Address to return the collateral to
     */
    function releaseCollateral(uint256 tokenId, address to) external {
        require(msg.sender == assetData[tokenId].loanVaultAddress, "Not authorized");
        require(assetData[tokenId].isCollateralized, "Not collateralized");
        
        assetData[tokenId].isCollateralized = false;
        assetData[tokenId].loanVaultAddress = address(0);
        
        emit AssetReleased(tokenId, to);
    }
    
    /**
     * @notice Transfer a liquidated asset to a new owner
     * @param tokenId ID of the token to transfer
     * @param to Address of the new owner
     * @param liquidationPrice Price at which the asset was liquidated
     */
    function transferLiquidatedAsset(uint256 tokenId, address to, uint256 liquidationPrice) external {
        require(msg.sender == assetData[tokenId].loanVaultAddress, "Not authorized");
        require(assetData[tokenId].isCollateralized, "Not collateralized");
        
        assetData[tokenId].isCollateralized = false;
        assetData[tokenId].loanVaultAddress = address(0);
        wasLiquidated[tokenId] = true;
        
        safeTransferFrom(ownerOf(tokenId), to, tokenId);
        
        emit AssetLiquidated(tokenId, to, liquidationPrice);
    }
    
    /**
     * @notice Check if an asset is being used as collateral
     * @param tokenId ID of the token to check
     */
    function isCollateralized(uint256 tokenId) external view returns (bool) {
        return assetData[tokenId].isCollateralized;
    }
    
    /**
     * @notice Get the loan vault address for a collateralized asset
     * @param tokenId ID of the token to check
     */
    function getLoanVault(uint256 tokenId) external view returns (address) {
        return assetData[tokenId].loanVaultAddress;
    }
    
    /**
     * @notice Check if an asset was previously liquidated
     * @param tokenId ID of the token to check
     */
    function isLiquidatedAsset(uint256 tokenId) external view returns (bool) {
        return wasLiquidated[tokenId];
    }
}
