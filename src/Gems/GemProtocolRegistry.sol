// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

// Interface for contracts with pause functionality
interface IPausable {
    function pause() external;
    function unpause() external;
}

/**
 * @title GemProtocolRegistry
 * @dev Central hub for the Gems RWA protocol that maintains addresses of all protocol contracts
 */
contract GemProtocolRegistry is Ownable, Pausable {
    
    address public userRegistry;
    address public rwaGemNft;
    address public collateralOracle;
    address public gemLendingPool;
    address public gemLoanVault;
    address public stablecoin;

    event ContractRegistered(string contractName, address contractAddress);
    event ProtocolPaused();
    event ProtocolUnpaused();

    constructor(address initialOwner) Ownable(initialOwner) {}

    /**
     * @notice Set the address of a protocol contract
     * @param contractName The name of the contract
     * @param contractAddress The address of the contract
     */
    function setContractAddress(string memory contractName, address contractAddress) external onlyOwner {
        require(contractAddress != address(0), "Invalid address");
        
        if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("UserRegistry"))) {
            userRegistry = contractAddress;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("RwaGemNft"))) {
            rwaGemNft = contractAddress;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("CollateralOracle"))) {
            collateralOracle = contractAddress;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("GemLendingPool"))) {
            gemLendingPool = contractAddress;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("GemLoanVault"))) {
            gemLoanVault = contractAddress;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("Stablecoin"))) {
            stablecoin = contractAddress;
        } else {
            revert("Unknown contract name");
        }
        
        emit ContractRegistered(contractName, contractAddress);
    }

    /**
     * @notice Get the address of a contract by name
     * @param contractName The name of the contract
     * @return The address of the contract
     */
    function getContractAddress(string memory contractName) external view returns (address) {
        if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("UserRegistry"))) {
            return userRegistry;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("RwaGemNft"))) {
            return rwaGemNft;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("CollateralOracle"))) {
            return collateralOracle;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("GemLendingPool"))) {
            return gemLendingPool;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("GemLoanVault"))) {
            return gemLoanVault;
        } else if (keccak256(abi.encodePacked(contractName)) == keccak256(abi.encodePacked("Stablecoin"))) {
            return stablecoin;
        } else {
            revert("Unknown contract name");
        }
    }

    /**
     * @notice Pause all protocol operations
     */
    function pauseProtocol() external onlyOwner {
        _pause();
        
        // Pause individual contracts if they have a pause function
        if (userRegistry != address(0)) {
            try IPausable(userRegistry).pause() {} catch {}
        }
        if (gemLendingPool != address(0)) {
            try IPausable(gemLendingPool).pause() {} catch {}
        }
        if (gemLoanVault != address(0)) {
            try IPausable(gemLoanVault).pause() {} catch {}
        }
        
        emit ProtocolPaused();
    }

    /**
     * @notice Unpause all protocol operations
     */
    function unpauseProtocol() external onlyOwner {
        _unpause();
        
        // Unpause individual contracts if they have an unpause function
        if (userRegistry != address(0)) {
            try IPausable(userRegistry).unpause() {} catch {}
        }
        if (gemLendingPool != address(0)) {
            try IPausable(gemLendingPool).unpause() {} catch {}
        }
        if (gemLoanVault != address(0)) {
            try IPausable(gemLoanVault).unpause() {} catch {}
        }
        
        emit ProtocolUnpaused();
    }
}
