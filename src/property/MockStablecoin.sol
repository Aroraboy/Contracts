// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC20} from "@openzeppelin/contracts/token/ERC20/ERC20.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";

/**
 * @title MockStablecoin
 * @dev A mock stablecoin for testing the RWA lending protocol
 * Represents a USD-pegged stablecoin with 6 decimals (like USDC)
 */
contract MockStablecoin is ERC20, Ownable {
    // Use 6 decimals like USDC
    uint8 private constant DECIMALS = 6;
    
    // Max supply of 1 billion tokens
    uint256 public constant MAX_SUPPLY = 1_000_000_000 * (10 ** DECIMALS);
    
    // Mapping to track if an address is a minter
    mapping(address => bool) public minters;
    
    event MinterSet(address indexed account, bool isMinter);

    constructor(address initialOwner) 
        ERC20("RWA Mock USD", "rUSD") 
        Ownable(initialOwner) 
    {
        // Set the deployer as initial minter
        minters[msg.sender] = true;
        emit MinterSet(msg.sender, true);
        
        // Mint initial supply of 10 million tokens to deployer
        _mint(msg.sender, 10_000_000 * (10 ** DECIMALS));
    }

    /**
     * @dev Returns the number of decimals used for token amounts
     */
    function decimals() public pure override returns (uint8) {
        return DECIMALS;
    }

    /**
     * @dev Adds or removes an address as a minter
     * @param _minter The address to modify minting rights for
     * @param _isActive Whether the address should be a minter
     */
    function setMinter(address _minter, bool _isActive) external onlyOwner {
        require(_minter != address(0), "Invalid minter address");
        minters[_minter] = _isActive;
        emit MinterSet(_minter, _isActive);
    }

    /**
     * @dev Mints new tokens. Only callable by authorized minters
     * @param _to The address to mint tokens to
     * @param _amount The amount of tokens to mint
     */
    function mint(address _to, uint256 _amount) external {
        require(minters[msg.sender], "Not a minter");
        require(_to != address(0), "Invalid recipient");
        require(totalSupply() + _amount <= MAX_SUPPLY, "Would exceed max supply");
        _mint(_to, _amount);
    }

    /**
     * @dev Burns tokens from the caller's balance
     * @param _amount The amount of tokens to burn
     */
    function burn(uint256 _amount) external {
        _burn(msg.sender, _amount);
    }

    /**
     * @dev Returns true if account is a minter
     * @param _account The address to check
     */
    function isMinter(address _account) external view returns (bool) {
        return minters[_account];
    }

    /**
     * @dev Mock function to get the current price of the token in USD (always returns 1)
     * This is useful for protocol integrations that might need to check the price
     */
    function getPrice() external pure returns (uint256) {
        return 1 * (10 ** DECIMALS); // 1 USD in 6 decimals
    }
}
