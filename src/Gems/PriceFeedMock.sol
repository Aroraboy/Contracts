// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

/**
 * @title PriceFeedMock
 * @dev Mock implementation of Chainlink price feed for testing purposes
 */
contract PriceFeedMock {
    int256 private price;
    uint8 private _decimals;
    string private _description;
    
    constructor(int256 initialPrice, uint8 decimals_, string memory description_) {
        price = initialPrice;
        _decimals = decimals_;
        _description = description_;
    }
    
    function latestRoundData() external view returns (
        uint80 roundId,
        int256 answer,
        uint256 startedAt,
        uint256 updatedAt,
        uint80 answeredInRound
    ) {
        return (
            uint80(0),       // roundId
            price,           // answer
            block.timestamp, // startedAt
            block.timestamp, // updatedAt
            uint80(0)        // answeredInRound
        );
    }
    
    function decimals() external view returns (uint8) {
        return _decimals;
    }
    
    function description() external view returns (string memory) {
        return _description;
    }
    
    function version() external pure returns (uint256) {
        return 1;
    }
    
    // Admin function to set price
    function setPrice(int256 newPrice) external {
        price = newPrice;
    }
}
