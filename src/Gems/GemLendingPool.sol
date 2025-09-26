// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {UserRegistry} from "./UserRegistry.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/**
 * @title GemLendingPool
 * @dev Manages deposits and loans for the Gems RWA protocol
 */
contract GemLendingPool is ERC20, Ownable, Pausable, ReentrancyGuard {
    
    address public immutable stablecoinAddress;
    address public immutable loanVaultAddress;
    address public immutable userRegistryAddress;

    event Deposit(address indexed lender, uint256 amount, uint256 sharesMinted);
    event Withdrawal(address indexed lender, uint256 amount, uint256 sharesBurned);
    event LoanFunded(address indexed borrower, uint256 amount);
    event RepaymentReceived(address indexed borrower, uint256 amount);

    constructor(
        address _stablecoinAddress,
        address _loanVaultAddress,
        address _userRegistryAddress,
        address initialOwner
    ) ERC20("GemLendToken", "gLEND") Ownable(initialOwner) {
        stablecoinAddress = _stablecoinAddress;
        loanVaultAddress = _loanVaultAddress;
        userRegistryAddress = _userRegistryAddress;
    }

    /**
     * @notice Get the current exchange rate between shares and stablecoins
     * @return The exchange rate with 18 decimals precision
     */
    function getExchangeRate() public view returns (uint256) {
        uint256 totalStablecoins = IERC20(stablecoinAddress).balanceOf(address(this));
        uint256 totalShares = totalSupply();

        uint256 EXCHANGE_RATE_DECIMALS = 1e18; 

        if (totalShares == 0) {
            return EXCHANGE_RATE_DECIMALS;
        }
        return (totalStablecoins * EXCHANGE_RATE_DECIMALS) / totalShares;
    }

    /**
     * @notice Deposit stablecoins into the lending pool
     * @param _amount The amount of stablecoins to deposit
     */
    function deposit(uint256 _amount) external nonReentrant whenNotPaused {
        require(_amount > 0, "Amount must be greater than zero");
        
        // Check if user is registered
        UserRegistry registry = UserRegistry(userRegistryAddress);
        require(registry.isRegistered(msg.sender), "User not registered");
        
        // Calculate shares to mint based on exchange rate
        uint256 sharesToMint = (_amount * 1e18) / getExchangeRate();

        // Transfer stablecoins from user to pool
        bool success = IERC20(stablecoinAddress).transferFrom(msg.sender, address(this), _amount);
        require(success, "TransferFrom failed");
        
        // Mint shares to user
        _mint(msg.sender, sharesToMint);
        
        // Update reputation score (positive)
        registry.updateReputationScore(msg.sender, 5);
        
        emit Deposit(msg.sender, _amount, sharesToMint);
    }
    
    /**
     * @notice Withdraw stablecoins from the lending pool
     * @param _sharesToBurn The amount of shares to burn
     */
    function withdraw(uint256 _sharesToBurn) external nonReentrant whenNotPaused {
        require(_sharesToBurn > 0, "Amount must be greater than zero");
        
        // Calculate stablecoins to return based on exchange rate
        uint256 stablecoinsToReturn = (_sharesToBurn * getExchangeRate()) / 1e18;

        // Burn shares
        _burn(msg.sender, _sharesToBurn);
        
        // Transfer stablecoins to user
        bool success = IERC20(stablecoinAddress).transfer(msg.sender, stablecoinsToReturn);
        require(success, "Transfer failed");

        emit Withdrawal(msg.sender, stablecoinsToReturn, _sharesToBurn);
    }
    
    /**
     * @notice Transfer stablecoins to a borrower
     * @param _to The address of the borrower
     * @param _amount The amount of stablecoins to transfer
     * @return True if the transfer was successful
     */
    function transferToBorrower(address _to, uint256 _amount) external returns (bool) {
        require(msg.sender == loanVaultAddress, "Caller is not the LoanVault");
        IERC20 stablecoin = IERC20(stablecoinAddress);
        bool success = stablecoin.transfer(_to, _amount);
        
        if (success) {
            emit LoanFunded(_to, _amount);
        }
        
        return success;
    }
    
    /**
     * @notice Receive loan repayment from the loan vault
     * @param _borrower The address of the borrower
     * @param _amount The amount of stablecoins being repaid
     */
    function receiveRepayment(address _borrower, uint256 _amount) external {
        require(msg.sender == loanVaultAddress, "Caller is not the LoanVault");
        
        bool success = IERC20(stablecoinAddress).transferFrom(msg.sender, address(this), _amount);
        require(success, "TransferFrom failed");
        
        emit RepaymentReceived(_borrower, _amount);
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
