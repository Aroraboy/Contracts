// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function approve(address spender, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface IIdentityAndReputation {
    function updateReputationScore(address user, int256 change) external;
}


contract LendingPool is ERC20, Ownable, Pausable, ReentrancyGuard {
    
    address public immutable stablecoinAddress;
    address public immutable loanVaultAddress;
    address public immutable identityAndReputationAddress;

    event Deposit(address indexed lender, uint256 amount, uint256 sharesMinted);
    event Withdrawal(address indexed lender, uint256 amount, uint256 sharesBurned);

    constructor(
        address _stablecoinAddress,
        address _loanVaultAddress,
        address _identityAndReputationAddress,
        address initialOwner
    ) ERC20("RwaLendToken", "RwaLend") Ownable(initialOwner) {
        stablecoinAddress = _stablecoinAddress;
        loanVaultAddress = _loanVaultAddress;
        identityAndReputationAddress = _identityAndReputationAddress;
    }

    function getExchangeRate() public view returns (uint256) {
        uint256 totalStablecoins = IERC20(stablecoinAddress).balanceOf(address(this));
        uint256 totalShares = totalSupply();

        uint256 EXCHANGE_RATE_DECIMALS = 1e18; 

        if (totalShares == 0) {
            return EXCHANGE_RATE_DECIMALS;
        }
        return (totalStablecoins * EXCHANGE_RATE_DECIMALS) / totalShares;
    }

    function deposit(uint256 _amount) external nonReentrant whenNotPaused {
        require(_amount > 0, "Amount must be greater than zero");
        
        uint256 sharesToMint = (_amount * getExchangeRate()) / 1e18;

        bool success = IERC20(stablecoinAddress).transferFrom(msg.sender, address(this), _amount);
        require(success, "TransferFrom failed");
        
        _mint(msg.sender, sharesToMint);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 5);
        
        emit Deposit(msg.sender, _amount, sharesToMint);
    }
    
    function withdraw(uint256 _sharesToBurn) external nonReentrant whenNotPaused {
        require(_sharesToBurn > 0, "Amount must be greater than zero");
        
        uint256 stablecoinsToReturn = (_sharesToBurn * getExchangeRate()) / 1e18;

        _burn(msg.sender, _sharesToBurn);
        
        bool success = IERC20(stablecoinAddress).transfer(msg.sender, stablecoinsToReturn);
        require(success, "Transfer failed");

        emit Withdrawal(msg.sender, stablecoinsToReturn, _sharesToBurn);
    }
    
    function transferToBorrower(address _to, uint256 _amount) external returns (bool) {
        require(msg.sender == loanVaultAddress, "Caller is not the LoanVault");
        IERC20 stablecoin = IERC20(stablecoinAddress);
        return stablecoin.transfer(_to, _amount);
    }
    
    function receiveRepayment(uint256 _amount) external {
        require(msg.sender == loanVaultAddress, "Caller is not the LoanVault");
        
        bool success = IERC20(stablecoinAddress).transferFrom(loanVaultAddress, address(this), _amount);
        require(success, "TransferFrom failed");
    }
}