// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

contract RwaNFT is ERC721URIStorage, Ownable {
    
    struct AssetData {
        uint256 value;
        string imagesHash;
        string area;
        string locality;
        string city;
        string physicalAddress;
        string longitudes;
        string latitudes;
        bytes legalDocumentHash;
        bool isLegallyAttested;
        bool isCollateralized;     // Whether asset is being used as collateral
        address loanVaultAddress;  // Address of loan vault if collateralized
    }

    UserRegistry public immutable userRegistry;
    mapping(uint256 => AssetData) public assetData;
    
    // A private counter to generate unique token IDs safely.
    uint256 private _nextTokenId;

    // Mapping to store approved loan vaults that can receive NFTs as collateral
    mapping(address => bool) public approvedLoanVaults;
    
    // Mapping to track if a token was part of a liquidation process
    mapping(uint256 => bool) public wasLiquidated;

    event AssetMinted(address indexed minter, uint256 indexed tokenId, string ipfsHash);
    event LegalAttestationUpdated(uint256 indexed tokenId, bool status);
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
    
    function mintAsset(
        address to, 
        string memory imagesHash,
        uint256 value,
        string memory area,
        string memory locality,
        string memory city,
        string memory physicalAddress,
        string memory longitudes,
        string memory latitudes,
        bytes memory legalDocumentHash
    ) external {
        require(userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.RWA_AGENT), "Caller must be a verified RWA Agent");
        require(userRegistry.isRegistered(to), "Recipient is not compliant");
        
        // This is the corrected way to get a new token ID.
        uint256 newTokenId = _nextTokenId;
        _nextTokenId++;

        _mint(to, newTokenId);
        _setTokenURI(newTokenId, imagesHash);
        
        assetData[newTokenId] = AssetData({
            value: value,
            imagesHash: imagesHash,
            area: area,
            locality: locality,
            city: city,
            physicalAddress: physicalAddress,
            longitudes: longitudes,
            latitudes: latitudes,
            legalDocumentHash: legalDocumentHash,
            isLegallyAttested: false,
            isCollateralized: false,
            loanVaultAddress: address(0)
        });

        emit AssetMinted(msg.sender, newTokenId, imagesHash);
    }
    
    function updateLegalStatus(uint256 tokenId, bool status) external {
        require(userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.LEGAL_OFFICIAL), "Caller must be a verified Legal Official");
        
        assetData[tokenId].isLegallyAttested = status;
        emit LegalAttestationUpdated(tokenId, status);
    }

    /**
     * @notice Approves or removes a loan vault that can receive NFTs as collateral
     * @param loanVault Address of the loan vault
     * @param isApproved Whether the vault is approved
     */
    function setLoanVaultApproval(address loanVault, bool isApproved) external onlyOwner {
        require(loanVault != address(0), "Loan vault address cannot be zero");
        approvedLoanVaults[loanVault] = isApproved;
        emit LoanVaultApprovalUpdated(loanVault, isApproved);
    }

    /**
     * @notice Deposits an NFT as collateral into an approved loan vault
     * @param tokenId ID of the NFT to deposit
     * @param loanVault Address of the loan vault to deposit into
     */
    function depositAsCollateral(uint256 tokenId, address loanVault) external {
        require(ownerOf(tokenId) == msg.sender, "Not token owner");
        require(approvedLoanVaults[loanVault], "Loan vault not approved");
        require(assetData[tokenId].isLegallyAttested, "Asset not legally attested");
        require(!assetData[tokenId].isCollateralized, "Asset already collateralized");
        
        // Mark the asset as collateralized
        assetData[tokenId].isCollateralized = true;
        assetData[tokenId].loanVaultAddress = loanVault;
        
        // Transfer the token to the loan vault
        _safeTransferWithCompliance(msg.sender, loanVault, tokenId);
        
        emit AssetCollateralized(tokenId, loanVault);
    }

    /**
     * @notice Called by loan vault to release collateral back to owner
     * @param tokenId ID of the NFT to release
     * @param to Address to send the NFT to
     */
    function releaseCollateral(uint256 tokenId, address to) external {
        require(assetData[tokenId].isCollateralized, "Asset not collateralized");
        require(msg.sender == assetData[tokenId].loanVaultAddress, "Not the loan vault");
        require(ownerOf(tokenId) == msg.sender, "Caller not current owner");
        require(userRegistry.isRegistered(to), "Recipient not registered");
        
        // Reset collateral status
        assetData[tokenId].isCollateralized = false;
        assetData[tokenId].loanVaultAddress = address(0);
        
        // Transfer token back to the borrower
        _safeTransferWithCompliance(msg.sender, to, tokenId);
        
        emit AssetReleased(tokenId, msg.sender);
    }
    
    /**
     * @notice Called by LiquidationManager to transfer liquidated asset to new owner
     * @param tokenId ID of the NFT being liquidated
     * @param to Address of the new owner (usually the liquidator)
     * @param liquidationPrice Price at which the asset was liquidated
     */
    function transferLiquidatedAsset(uint256 tokenId, address to, uint256 liquidationPrice) external {
        require(assetData[tokenId].isCollateralized, "Asset not collateralized");
        require(msg.sender == assetData[tokenId].loanVaultAddress || 
                approvedLoanVaults[msg.sender], "Not authorized");
        require(userRegistry.isRegistered(to), "Recipient not registered");
        
        // Reset collateral status
        assetData[tokenId].isCollateralized = false;
        assetData[tokenId].loanVaultAddress = address(0);
        
        // Mark the token as having been liquidated
        wasLiquidated[tokenId] = true;
        
        // Transfer token to the new owner
        _safeTransferWithCompliance(ownerOf(tokenId), to, tokenId);
        
        emit AssetLiquidated(tokenId, to, liquidationPrice);
    }

    function canTransfer(address from, address to, uint256 tokenId) public view returns (bool) {
        if (to == address(0)) {
            return false;
        }
        
        // If the transfer is to/from an approved loan vault, bypass some checks
        if (approvedLoanVaults[from] || approvedLoanVaults[to]) {
            return true;
        }
        
        if (!userRegistry.isRegistered(from) || !userRegistry.isRegistered(to)) {
            return false;
        }
        if (!assetData[tokenId].isLegallyAttested) {
            return false;
        }
        
        // Don't allow transferring collateralized assets except by the loan vault
        if (assetData[tokenId].isCollateralized && 
            from != assetData[tokenId].loanVaultAddress) {
            return false;
        }
        
        return true;
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 tokenId,
        bytes memory data
    ) public virtual override(ERC721, IERC721) {
        require(canTransfer(from, to, tokenId), "Transfer failed: Compliance check failed");
        super.safeTransferFrom(from, to, tokenId, data);
    }
    
    /**
     * @dev Internal helper function for safe transfers with compliance checks
     * Used by our contract's methods to ensure compliance
     */
    function _safeTransferWithCompliance(
        address from,
        address to,
        uint256 tokenId
    ) internal {
        require(canTransfer(from, to, tokenId), "Transfer failed: Compliance check failed");
        safeTransferFrom(from, to, tokenId, "");
    }
    
    /**
     * @dev We need to override transferFrom to enforce our compliance checks
     */
    function transferFrom(
        address from,
        address to,
        uint256 tokenId
    ) public virtual override(ERC721, IERC721) {
        require(canTransfer(from, to, tokenId), "Transfer failed: Compliance check failed");
        super.transferFrom(from, to, tokenId);
    }
    
    function supportsInterface(bytes4 interfaceId) public view virtual override(ERC721URIStorage) returns (bool) {
        return super.supportsInterface(interfaceId);
    }
    
    function tokenURI(uint256 tokenId) public view virtual override(ERC721URIStorage) returns (string memory) {
        return super.tokenURI(tokenId);
    }
    
    /**
     * @notice Checks if the asset is currently used as collateral
     * @param tokenId The ID of the asset to check
     * @return True if the asset is collateralized, false otherwise
     */
    function isCollateralized(uint256 tokenId) external view returns (bool) {
        return assetData[tokenId].isCollateralized;
    }

    /**
     * @notice Returns the loan vault address if the asset is collateralized
     * @param tokenId The ID of the asset to check
     * @return The address of the loan vault
     */
    function getLoanVault(uint256 tokenId) external view returns (address) {
        return assetData[tokenId].loanVaultAddress;
    }
    
    /**
     * @notice Checks if the asset was liquidated in the past
     * @param tokenId The ID of the asset to check
     * @return True if the asset was liquidated, false otherwise
     */
    function isLiquidatedAsset(uint256 tokenId) external view returns (bool) {
        return wasLiquidated[tokenId];
    }
    
    /**
     * @notice Updates the asset value after revaluation
     * @param tokenId The ID of the asset to update
     * @param newValue The new value of the asset
     */
    function updateAssetValue(uint256 tokenId, uint256 newValue) external {
        require(
            userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.RWA_AGENT) || 
            approvedLoanVaults[msg.sender],
            "Not authorized"
        );
        assetData[tokenId].value = newValue;
    }
}