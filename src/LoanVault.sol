// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {ERC721} from "@openzeppelin/contracts/token/ERC721/ERC721.sol";
import {IERC721Receiver} from "@openzeppelin/contracts/token/ERC721/IERC721Receiver.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {UserRegistry} from "./UserRegistry.sol";
import {IdentityAndReputation} from "./IdentityAndReputation.sol";

interface IERC20 {
    function transfer(address to, uint256 amount) external returns (bool);
    function transferFrom(address from, address to, uint256 amount) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

interface ICollateralOracle {
    function getHealthFactor(uint256 collateralId, uint256 loanAmount) external view returns (uint256);
}

interface IIdentityAndReputation {
    function updateReputationScore(address user, int256 change) external;
}

contract LoanVault is Ownable, IERC721Receiver, ReentrancyGuard, Pausable {
    using SafeERC20 for IERC20;

    address public immutable rwaNftAddress;
    address public immutable stablecoinAddress;
    address public immutable userRegistryAddress;
    address public immutable collateralOracleAddress;
    address public immutable identityAndReputationAddress;
    address public liquidationAgentAddress; // New state variable.

    uint256 public constant EVALUATION_INTERVAL = 7 days;
    mapping(uint256 => uint256) public lastEvaluationTime;

    struct Loan {
        address borrower;
        uint256 loanAmount;
        uint256 collateralId;
        uint256 repaymentDue;
        bool isRepaid;
        bool isLiquidated;
    }

    uint256 public loanCounter;
    mapping(uint256 => Loan) public loans;
    mapping(uint256 => uint256) public loanByCollateralId;

    event LoanIssued(uint256 indexed loanId, address indexed borrower, uint256 collateralId, uint256 amount);
    event LoanRepaid(uint256 indexed loanId, address indexed borrower);
    event LiquidationRequested(uint256 indexed loanId, address indexed liquidator);

    constructor(
        address _rwaNftAddress,
        address _stablecoinAddress,
        address _userRegistryAddress,
        address _collateralOracleAddress,
        address _identityAndReputationAddress,
        address _initialOwner
    ) Ownable(_initialOwner) {
        rwaNftAddress = _rwaNftAddress;
        stablecoinAddress = _stablecoinAddress;
        userRegistryAddress = _userRegistryAddress;
        collateralOracleAddress = _collateralOracleAddress;
        identityAndReputationAddress = _identityAndReputationAddress;
        liquidationAgentAddress = _initialOwner; // Default to owner, but can be changed.
    }
    
    function setLiquidationAgentAddress(address _newAgent) external onlyOwner {
        liquidationAgentAddress = _newAgent;
    }

    function onERC721Received(
        address operator,
        address from,
        uint256 tokenId,
        bytes calldata data
    ) external override returns (bytes4) {
        require(msg.sender == rwaNftAddress, "Invalid token received");
        return this.onERC721Received.selector;
    }

    function depositCollateralAndBorrow(
        uint256 _collateralId,
        uint256 _loanAmount
    ) external nonReentrant whenNotPaused {
        UserRegistry userRegistry = UserRegistry(userRegistryAddress);
        ERC721 rwaNft = ERC721(rwaNftAddress);

        require(userRegistry.isRegistered(msg.sender), "User not registered");
        require(rwaNft.ownerOf(_collateralId) == address(this), "NFT not in vault");
        require(loanByCollateralId[_collateralId] == 0, "Collateral is already in use for a loan");

        loanCounter++;
        uint256 currentLoanId = loanCounter;
        
        loans[currentLoanId] = Loan({
            borrower: msg.sender,
            loanAmount: _loanAmount,
            collateralId: _collateralId,
            repaymentDue: block.timestamp + 30 days,
            isRepaid: false,
            isLiquidated: false
        });
        
        loanByCollateralId[_collateralId] = currentLoanId;
        lastEvaluationTime[currentLoanId] = block.timestamp;

        IERC20 stablecoin = IERC20(stablecoinAddress);
        stablecoin.transfer(msg.sender, _loanAmount);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 10);
        
        emit LoanIssued(currentLoanId, msg.sender, _collateralId, _loanAmount);
    }

    function repayLoanAndReclaim(uint256 _loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[_loanId];
        
        require(loan.borrower == msg.sender, "You are not the borrower");
        require(!loan.isRepaid, "Loan has already been repaid");
        require(!loan.isLiquidated, "Loan has been liquidated");

        IERC20 stablecoin = IERC20(stablecoinAddress);
        stablecoin.transferFrom(msg.sender, address(this), loan.loanAmount);

        loan.isRepaid = true;

        ERC721 rwaNft = ERC721(rwaNftAddress);
        rwaNft.safeTransferFrom(address(this), msg.sender, loan.collateralId);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(msg.sender, 50);

        emit LoanRepaid(_loanId, msg.sender);
    }
    
    function checkAndLiquidateLoan(uint256 _loanId) external nonReentrant whenNotPaused {
        Loan storage loan = loans[_loanId];
        
        require(!loan.isRepaid && !loan.isLiquidated, "Loan is no longer active");
        require(block.timestamp >= lastEvaluationTime[_loanId] + EVALUATION_INTERVAL, "Evaluation not yet due.");

        ICollateralOracle collateralOracle = ICollateralOracle(collateralOracleAddress);
        uint256 healthFactor = collateralOracle.getHealthFactor(loan.collateralId, loan.loanAmount);
        
        if (healthFactor < 100) {
            _liquidateLoan(_loanId);
        }
        
        lastEvaluationTime[_loanId] = block.timestamp;
    }

    function _liquidateLoan(uint256 _loanId) internal {
        Loan storage loan = loans[_loanId];
        
        loan.isLiquidated = true;
        
        ERC721 rwaNft = ERC721(rwaNftAddress);
        rwaNft.safeTransferFrom(address(this), liquidationAgentAddress, loan.collateralId);

        IIdentityAndReputation identityAndReputation = IIdentityAndReputation(identityAndReputationAddress);
        identityAndReputation.updateReputationScore(loan.borrower, -100);

        emit LiquidationRequested(_loanId, msg.sender);
    }
}