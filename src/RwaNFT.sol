// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {ERC721URIStorage} from "@openzeppelin/contracts/token/ERC721/extensions/ERC721URIStorage.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";
import {IERC721} from "@openzeppelin/contracts/token/ERC721/IERC721.sol";

contract RwaNFT is ERC721, ERC721URIStorage, Ownable {
    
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
    }

    UserRegistry public immutable userRegistry;
    mapping(uint256 => AssetData) public assetData;
    
    // A private counter to generate unique token IDs safely.
    uint256 private _nextTokenId;

    event AssetMinted(address indexed minter, uint256 indexed tokenId, string ipfsHash);
    event LegalAttestationUpdated(uint256 indexed tokenId, bool status);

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
            isLegallyAttested: false
        });

        emit AssetMinted(msg.sender, newTokenId, imagesHash);
    }
    
    function updateLegalStatus(uint256 tokenId, bool status) external {
        require(userRegistry.isVerifiedAgent(msg.sender, IdentityAndReputation.AgentRole.LEGAL_OFFICIAL), "Caller must be a verified Legal Official");
        
        assetData[tokenId].isLegallyAttested = status;
        emit LegalAttestationUpdated(tokenId, status);
    }

    function canTransfer(address from, address to, uint256 tokenId) public view returns (bool) {
        if (to == address(0)) {
            return false;
        }
        if (!userRegistry.isRegistered(from) || !userRegistry.isRegistered(to)) {
            return false;
        }
        if (!assetData[tokenId].isLegallyAttested) {
            return false;
        }
        return true;
    }

    function safeTransferFrom(
        address from,
        address to,
        uint256 tokenId,
        bytes memory data
    ) public override(ERC721, IERC721) {
        require(canTransfer(from, to, tokenId), "Transfer failed: Compliance check failed");
        super.safeTransferFrom(from, to, tokenId, data);
    }
    
    function supportsInterface(bytes4 interfaceId) public view override(ERC721, ERC721URIStorage) returns (bool) {
        return super.supportsInterface(interfaceId);
    }
    
    function tokenURI(uint256 tokenId) public view override(ERC721, ERC721URIStorage) returns (string memory) {
        return super.tokenURI(tokenId);
    }
}