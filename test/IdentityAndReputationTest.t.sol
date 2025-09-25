// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import "forge-std/Test.sol";
import "../src/IdentityAndReputation.sol";

contract IdentityAndReputationTest is Test {
    IdentityAndReputation internal idRep;

    address internal admin = address(0xA11CE);
    address internal reputationManager = address(0xBEEF);
    address internal kycVerifier = address(0xCAFE);
    address internal agent1 = address(0x1111);
    address internal agent2 = address(0x2222);
    address internal randomUser = address(0x3333);

    event KYCStatusUpdated(address indexed user, bool isVerified);
    event AgentRegistered(address indexed agentAddress, IdentityAndReputation.AgentRole role);
    event ReputationScoreUpdated(address indexed agentAddress, int256 newScore);

    function setUp() public {
        vm.prank(admin);
        idRep = new IdentityAndReputation();

        // grant roles
        vm.startPrank(admin);
        idRep.grantRole(idRep.REPUTATION_MANAGER_ROLE(), reputationManager);
        idRep.grantRole(idRep.KYC_VERIFIER_ROLE(), kycVerifier);
        vm.stopPrank();
    }

    /*///////////////////////////////////////////////////////////////
                                KYC TESTS
    //////////////////////////////////////////////////////////////*/

    function testSetKYCStatus() public {
        vm.prank(kycVerifier);
        vm.expectEmit(true, true, false, true);
        emit KYCStatusUpdated(agent1, true);
        idRep.setKYCStatus(agent1, true);

        assertTrue(idRep.isKYCVerified(agent1));
    }

    function test_Revert_SetKYCStatusWithoutRole() public {
        vm.prank(randomUser);
        vm.expectRevert(); // OpenZeppelin AccessControl revert
        idRep.setKYCStatus(agent1, true);
    }

    function testUnsetKYCStatus() public {
        vm.startPrank(kycVerifier);
        idRep.setKYCStatus(agent1, true);
        idRep.setKYCStatus(agent1, false);
        vm.stopPrank();

        assertFalse(idRep.isKYCVerified(agent1));
    }

    /*///////////////////////////////////////////////////////////////
                              AGENT TESTS
    //////////////////////////////////////////////////////////////*/

    function testRegisterAgent() public {
        vm.prank(reputationManager);
        vm.expectEmit(true, true, false, true);
        emit AgentRegistered(agent1, IdentityAndReputation.AgentRole.RWA_AGENT);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.RWA_AGENT);

        assertTrue(idRep.isAgent(agent1));
        assertEq(uint(idRep.getAgentRole(agent1)), uint(IdentityAndReputation.AgentRole.RWA_AGENT));
        assertEq(idRep.getReputationScore(agent1), 0);
    }

    function test_Revert_RegisterAgentTwice() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.SALES_AGENT);

        vm.expectRevert(bytes("IdentityAndReputation: Agent already registered"));
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.LEGAL_OFFICIAL);
        vm.stopPrank();
    }

    function test_Revert_RegisterAgentWithoutRole() public {
        vm.prank(randomUser);
        vm.expectRevert(); // AccessControl revert
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.GENERAL_USER);
    }

    /*///////////////////////////////////////////////////////////////
                        REPUTATION SCORE TESTS
    //////////////////////////////////////////////////////////////*/

    function testIncreaseReputationScore() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.RWA_AGENT);

        vm.expectEmit(true, true, false, true);
        emit ReputationScoreUpdated(agent1, 10);
        idRep.updateReputationScore(agent1, 10);

        assertEq(idRep.getReputationScore(agent1), 10);
        vm.stopPrank();
    }

    function testDecreaseReputationScore() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.RWA_AGENT);
        idRep.updateReputationScore(agent1, 15);
        idRep.updateReputationScore(agent1, -5);
        vm.stopPrank();

        assertEq(idRep.getReputationScore(agent1), 10);
    }

    function testReputationDoesNotGoNegative() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.RWA_AGENT);
        idRep.updateReputationScore(agent1, 5);

        idRep.updateReputationScore(agent1, -100);
        vm.stopPrank();

        assertEq(idRep.getReputationScore(agent1), 0);
    }

    function test_Revert_UpdateReputationOfNonAgent() public {
        vm.prank(reputationManager);
        vm.expectRevert(bytes("IdentityAndReputation: Agent not registered"));
        idRep.updateReputationScore(randomUser, 5);
    }

    function test_Revert_UpdateReputationWithoutRole() public {
        vm.startPrank(admin);
        idRep.revokeRole(idRep.REPUTATION_MANAGER_ROLE(), admin);
        vm.stopPrank();

        vm.prank(admin);
        vm.expectRevert(); // AccessControl revert
        idRep.updateReputationScore(agent1, 10);
    }

    /*///////////////////////////////////////////////////////////////
                        ROLE & ACCESS CONTROL TESTS
    //////////////////////////////////////////////////////////////*/

    function testAdminHasAllRolesInitially() public {
        assertTrue(idRep.hasRole(idRep.DEFAULT_ADMIN_ROLE(), admin));
        assertTrue(idRep.hasRole(idRep.REPUTATION_MANAGER_ROLE(), admin));
        assertTrue(idRep.hasRole(idRep.KYC_VERIFIER_ROLE(), admin));
    }

    function testGrantAndRevokeRole() public {
        vm.startPrank(admin);
        idRep.grantRole(idRep.REPUTATION_MANAGER_ROLE(), randomUser);
        assertTrue(idRep.hasRole(idRep.REPUTATION_MANAGER_ROLE(), randomUser));

        idRep.revokeRole(idRep.REPUTATION_MANAGER_ROLE(), randomUser);
        assertFalse(idRep.hasRole(idRep.REPUTATION_MANAGER_ROLE(), randomUser));
        vm.stopPrank();
    }

    /*///////////////////////////////////////////////////////////////
                             EDGE CASES
    //////////////////////////////////////////////////////////////*/

    function testRegisterMultipleAgents() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.SALES_AGENT);
        idRep.registerAgent(agent2, IdentityAndReputation.AgentRole.GENERAL_USER);
        vm.stopPrank();

        assertTrue(idRep.isAgent(agent1));
        assertTrue(idRep.isAgent(agent2));
    }

    function testUpdateReputationWithZeroChange() public {
        vm.startPrank(reputationManager);
        idRep.registerAgent(agent1, IdentityAndReputation.AgentRole.LEGAL_OFFICIAL);
        idRep.updateReputationScore(agent1, 0);
        vm.stopPrank();

        assertEq(idRep.getReputationScore(agent1), 0);
    }
}
