// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {LaunchpadToken} from "../../src/core/LaunchpadToken.sol";
import {LiquidityLocker} from "../../src/legacy/LiquidityLocker.sol";
import {LaunchpadFactory} from "../../src/legacy/LaunchpadFactory.sol";
import {ILaunchpadToken} from "../../src/interfaces/ILaunchpadToken.sol";
import {ILaunchpadFactory} from "../../src/interfaces/ILaunchpadFactory.sol";
import {HolderFeeDistributor} from "../../src/legacy/HolderFeeDistributor.sol";
import {
    MockWETH,
    MockUniswapV3Factory,
    MockPositionManager,
    MockSwapRouter
} from "../Mocks.sol";

contract LaunchpadTest is Test {
    MockWETH public weth;
    MockUniswapV3Factory public v3Factory;
    MockPositionManager public positionManager;
    MockSwapRouter public swapRouter;
    LaunchpadFactory public factory;
    LiquidityLocker public locker;

    address public deployer = address(0x1111);
    address public buyer1 = address(0x2222);
    address public buyer2 = address(0x3333);
    address public protocolFeeRecipient = address(0x9999);

    function setUp() public {
        weth = new MockWETH();
        v3Factory = new MockUniswapV3Factory();
        positionManager = new MockPositionManager();
        swapRouter = new MockSwapRouter();

        vm.deal(deployer, 100 ether);
        vm.deal(buyer1, 100 ether);
        vm.deal(buyer2, 100 ether);

        factory = new LaunchpadFactory(
            address(v3Factory),
            address(positionManager),
            address(swapRouter),
            address(weth),
            protocolFeeRecipient
        );

        locker = LiquidityLocker(factory.locker());
    }

    function test_TokenMetadataAndFixedSupply() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials({
            twitter: "https://x.com/protolaunch",
            telegram: "https://t.me/protolaunch",
            discord: "https://discord.gg/proto",
            website: "https://proto.fun",
            farcaster: "https://warpcast.com/proto"
        });

        vm.prank(deployer);
        LaunchpadToken token = new LaunchpadToken();
        token.initialize(
            "Proto Token",
            "PROTO",
            "ipfs://QmLogoHash",
            "Institutional launchpad token",
            socials,
            deployer,
            address(weth),
            deployer
        );

        assertEq(token.name(), "Proto Token");
        assertEq(token.symbol(), "PROTO");
        assertEq(token.decimals(), 18);
        assertEq(token.totalSupply(), 1_000_000_000 * 10**18);
        assertEq(token.balanceOf(deployer), 1_000_000_000 * 10**18);
        assertEq(token.logo(), "ipfs://QmLogoHash");
        assertEq(token.description(), "Institutional launchpad token");
        assertEq(token.deployer(), deployer);
        assertEq(token.pairedToken(), address(weth));

        (
            string memory tw,
            string memory tg,
            string memory dc,
            string memory web,
            string memory fc
        ) = token.socials();
        assertEq(tw, "https://x.com/protolaunch");
        assertEq(tg, "https://t.me/protolaunch");
        assertEq(dc, "https://discord.gg/proto");
        assertEq(web, "https://proto.fun");
        assertEq(fc, "https://warpcast.com/proto");

        // Aggregator aliases read the same stored metadata.
        assertEq(token.image(), "ipfs://QmLogoHash");
        assertEq(token.logoURI(), "ipfs://QmLogoHash");
        assertEq(token.twitter(), "https://x.com/protolaunch");
        assertEq(token.telegram(), "https://t.me/protolaunch");
        assertEq(token.website(), "https://proto.fun");

        string memory expected =
            'data:application/json;utf8,{"name":"Proto Token","symbol":"PROTO","image":"ipfs://QmLogoHash","external_url":"https://proto.fun","twitter":"https://x.com/protolaunch","telegram":"https://t.me/protolaunch"}';
        assertEq(token.contractURI(), expected);
        assertEq(token.metadataURI(), expected);
    }

    function test_ContractURIEscapesJson() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        vm.prank(deployer);
        LaunchpadToken token = new LaunchpadToken();
        token.initialize(
            string(abi.encodePacked('Say "hi"', bytes1(0x0a))),
            "A\\B",
            "",
            "",
            socials,
            deployer,
            address(weth),
            deployer
        );
        assertEq(
            token.contractURI(),
            'data:application/json;utf8,{"name":"Say \\"hi\\"\\u000a","symbol":"A\\\\B","image":"","external_url":"","twitter":"","telegram":""}'
        );
    }

    function test_TokenCreatorTaxes() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");

        vm.startPrank(deployer);
        LaunchpadToken token = new LaunchpadToken();
        token.initialize(
            "Tax Token",
            "TAX",
            "ipfs://tax",
            "Token with creator buy/sell taxes",
            socials,
            deployer,
            address(weth),
            deployer
        );

        address taxRecipient = address(0x5555);
        address mockPool = address(0x6666);

        token.setLiquidityPool(mockPool);
        // Seed mock pool with tokens before configuring taxes
        token.transfer(mockPool, 10_000_000 * 10**18);

        // Configure 5% buy tax (500 bps) and 10% sell tax (1000 bps) in the launch window
        token.setInitialTaxConfig(500, 1000, taxRecipient);
        vm.stopPrank();

        (uint16 buyBps, uint16 sellBps, address recipient) = token.taxConfig();
        assertEq(buyBps, 500);
        assertEq(sellBps, 1000);
        assertEq(recipient, taxRecipient);

        vm.roll(block.number + 5);

        // 1. Test Buy Tax (from mockPool to buyer1): 5% tax should be deducted
        uint256 buyAmount = 100_000 * 10**18;
        vm.prank(mockPool);
        token.transfer(buyer1, buyAmount);

        uint256 expectedTax = (buyAmount * 500) / 10000;
        uint256 expectedReceived = buyAmount - expectedTax;

        assertEq(token.balanceOf(taxRecipient), expectedTax);
        assertEq(token.balanceOf(buyer1), expectedReceived);

        // 2. Test Sell Tax (from buyer1 to mockPool): 10% tax should be deducted
        uint256 sellAmount = 50_000 * 10**18;
        vm.prank(buyer1);
        token.transfer(mockPool, sellAmount);

        uint256 expectedSellTax = (sellAmount * 1000) / 10000;
        assertEq(token.balanceOf(taxRecipient), expectedTax + expectedSellTax);
    }
    function test_SetInitialTaxConfigAtCreation() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");

        vm.startPrank(deployer);
        LaunchpadToken token = new LaunchpadToken();
        token.initialize(
            "Initial Tax Token",
            "ITAX",
            "ipfs://itax",
            "Token with 1% initial tax",
            socials,
            deployer,
            address(weth),
            deployer
        );

        address taxRecipient = address(0x5555);

        // Creator sets initial 1% tax (100 bps) immediately at creation without 24h timelock
        token.setInitialTaxConfig(100, 100, taxRecipient);
        vm.stopPrank();

        (uint16 buyBps, uint16 sellBps, address recipient) = token.taxConfig();
        assertEq(buyBps, 100, "buy tax must be 100 bps immediately");
        assertEq(sellBps, 100, "sell tax must be 100 bps immediately");
        assertEq(recipient, taxRecipient, "recipient set correctly");

        // Setting initial tax again fails (cannot overwrite baseline tax without 24h timelock)
        vm.prank(deployer);
        vm.expectRevert(LaunchpadToken.Unauthorized.selector);
        token.setInitialTaxConfig(200, 200, taxRecipient);
    }

    function test_AntiSnipeProtection() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");

        vm.startPrank(deployer);
        LaunchpadToken token = new LaunchpadToken();
        token.initialize(
            "AntiSnipe",
            "SNIPE",
            "ipfs://snipe",
            "Anti-snipe test",
            socials,
            deployer,
            address(weth),
            deployer
        );

        address mockPool = address(0x9999);
        token.setLiquidityPool(mockPool);
        // Fund mock pool with 200M tokens
        token.transfer(mockPool, 200_000_000 * 10**18);
        vm.stopPrank();
        // Block 0 (launchBlock): Only deployer can buy from pool
        vm.prank(mockPool);
        vm.expectRevert(LaunchpadToken.OnlyDeployerCanBuyAtLaunchBlock.selector);
        token.transfer(buyer1, 1_000 * 10**18);

        // Deployer can buy at launch block
        vm.prank(mockPool);
        token.transfer(deployer, 1_000 * 10**18);

        // Block 1 (launchBlock + 1): Max buy is 5.5% (55M), Max wallet is 5% (50M)
        vm.roll(block.number + 1);

        // Exceed max wallet: 51M tokens (> 50M max wallet)
        vm.prank(mockPool);
        vm.expectRevert(LaunchpadToken.MaxWalletExceeded.selector);
        token.transfer(buyer1, 51_000_000 * 10**18);

        // Valid buy within limits: 40M tokens
        vm.prank(mockPool);
        token.transfer(buyer1, 40_000_000 * 10**18);
        assertEq(token.balanceOf(buyer1), 40_000_000 * 10**18);

        // Second buy exceeding max wallet cumulative: +15M = 55M > 50M
        vm.prank(mockPool);
        vm.expectRevert(LaunchpadToken.MaxWalletExceeded.selector);
        token.transfer(buyer1, 15_000_000 * 10**18);

        // Block 3 (restrictionsEndBlock + 1): All restrictions lifted
        vm.roll(block.number + 2);
        vm.prank(mockPool);
        token.transfer(buyer2, 60_000_000 * 10**18);
        assertEq(token.balanceOf(buyer2), 60_000_000 * 10**18);
    }

    function test_AtomicLaunchToken() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials({
            twitter: "https://x.com/atomic",
            telegram: "https://t.me/atomic",
            discord: "",
            website: "https://atomic.fun",
            farcaster: ""
        });

        uint256 initialBuyEth = 0.5 ether;
        uint256 totalCost = factory.launchFee() + initialBuyEth;

        vm.prank(deployer);
        (address tokenAddress, address poolAddress) = factory.launchToken{value: totalCost}(
            "Atomic Token",
            "ATOMIC",
            "ipfs://atomicLogo",
            "Atomic launch test token",
            socials,
            initialBuyEth
        );

        assertTrue(tokenAddress != address(0));
        assertTrue(poolAddress != address(0));

        ILaunchpadFactory.LaunchedToken memory launchData = factory.getLaunchedToken(tokenAddress);
        assertTrue(launchData.exists);
        assertEq(launchData.token, tokenAddress);
        assertEq(launchData.deployer, deployer);
        assertEq(launchData.initialBuyAmount, initialBuyEth);
        assertEq(launchData.supply, 1_000_000_000 * 10**18);

        // Liquidity locker verification
        assertEq(locker.tokenPositions(tokenAddress), launchData.positionId);
        assertEq(locker.tokenDeployers(tokenAddress), deployer);
    }

    function test_GraduationStatus() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");

        vm.deal(deployer, 10 ether);
        vm.prank(deployer);
        (address tokenAddress, address poolAddress) = factory.launchToken{value: factory.launchFee()}(
            "Graduation Token",
            "GRAD",
            "ipfs://grad",
            "Graduation test",
            socials,
            0
        );

        (uint256 paired, uint256 threshold, bool graduated) = factory.graduationStatus(tokenAddress);
        assertEq(paired, 0);
        assertEq(threshold, 4.2 ether);
        assertFalse(graduated);

        // Simulate trades pairing 5 WETH into the pool (> 4.2 ETH threshold)
        weth.deposit{value: 5 ether}();
        weth.transfer(poolAddress, 5 ether);

        (paired, threshold, graduated) = factory.graduationStatus(tokenAddress);
        assertEq(paired, 5 ether);
        assertTrue(graduated);
    }

    function test_FeeClaimAndSplitDistribution() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");

        vm.deal(deployer, 10 ether);
        vm.startPrank(deployer);
        (address tokenAddress, ) = factory.launchToken{value: factory.launchFee()}(
            "Fee Token",
            "FEE",
            "ipfs://fee",
            "Fee description",
            socials,
            0
        );
        address creatorFeeRecipient = address(0x8888);
        locker.setFeeRedirect(tokenAddress, creatorFeeRecipient);
        vm.warp(block.timestamp + 48 hours + 1);
        locker.acceptFeeRedirect(tokenAddress);

        // Fund positionManager with 1 WETH so mock collect transfer succeeds
        weth.deposit{value: 1 ether}();
        weth.transfer(address(positionManager), 1 ether);

        uint256 prevProtocolBal = weth.balanceOf(protocolFeeRecipient);
        (uint256 creatorTokenFee, uint256 creatorWethFee) = locker.claimFees(tokenAddress);
        vm.stopPrank();
        assertEq(creatorTokenFee, 700 * 10**18);
        assertEq(creatorWethFee, 0.7 ether);
        assertEq(weth.balanceOf(protocolFeeRecipient) - prevProtocolBal, 0.3 ether);
        assertEq(weth.balanceOf(creatorFeeRecipient), 0.7 ether);
    }

    function test_FeeRedirectRestrictedToDeployer_BUG06() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        vm.deal(deployer, 10 ether);
        vm.startPrank(deployer);
        (address tokenAddress, ) = factory.launchToken{value: factory.launchFee()}(
            "Fee Test Token",
            "FTT",
            "ipfs://ftt",
            "Fee description",
            socials,
            0
        );
        vm.stopPrank();

        // Contract owner or third party cannot redirect fees
        vm.prank(address(0x9999));
        vm.expectRevert(LiquidityLocker.Unauthorized.selector);
        locker.setFeeRedirect(tokenAddress, address(0x9999));

        address lockerOwner = locker.owner();
        vm.prank(lockerOwner);
        vm.expectRevert(LiquidityLocker.Unauthorized.selector);
        locker.setFeeRedirect(tokenAddress, lockerOwner);

        // Third party cannot call claimFees
        vm.prank(address(0x9999));
        vm.expectRevert(LiquidityLocker.Unauthorized.selector);
        locker.claimFees(tokenAddress);
    }

    function test_FeeRedirectCancelAndClaimByRedirect() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        vm.deal(deployer, 10 ether);
        vm.startPrank(deployer);
        (address tokenAddress, ) = factory.launchToken{value: factory.launchFee()}(
            "Redirect Test Token",
            "RTT",
            "ipfs://rtt",
            "Testing cancel redirect",
            socials,
            0
        );
        address redirect1 = address(0x7777);
        address redirect2 = address(0x8888);

        // 1. Propose redirect1 and cancel
        locker.setFeeRedirect(tokenAddress, redirect1);
        locker.cancelFeeRedirect(tokenAddress);

        // 2. Warp and try to accept — reverts because cancelled
        vm.warp(block.timestamp + 49 hours);
        vm.expectRevert(LiquidityLocker.NoPendingRedirect.selector);
        locker.acceptFeeRedirect(tokenAddress);

        // 3. Propose redirect2 and accept
        locker.setFeeRedirect(tokenAddress, redirect2);
        vm.warp(block.timestamp + 100 hours);
        locker.acceptFeeRedirect(tokenAddress);
        assertEq(locker.feeRedirects(tokenAddress), redirect2);

        // 4. Fund positionManager with 1 WETH
        weth.deposit{value: 1 ether}();
        weth.transfer(address(positionManager), 1 ether);
        vm.stopPrank();

        // 5. ClaimFees by redirect2 succeeds
        vm.prank(redirect2);
        locker.claimFees(tokenAddress);
        assertEq(weth.balanceOf(redirect2), 0.7 ether);
    }

    function test_TaxLockedAfterLaunchWindow_M01() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        vm.deal(deployer, 10 ether);
        vm.startPrank(deployer);
        (address tokenAddress, ) = factory.launchToken{value: factory.launchFee()}(
            "Tax Token",
            "TAX",
            "ipfs://tax",
            "Testing tax config permissions",
            socials,
            0
        );
        vm.stopPrank();

        LaunchpadToken token = LaunchpadToken(payable(tokenAddress));

        // Only the deployer or the factory may set the launch tax
        vm.prank(address(0xDEADBEEF));
        vm.expectRevert(LaunchpadToken.Unauthorized.selector);
        token.setInitialTaxConfig(100, 100, address(0));

        // The tax is locked once the launch window closes: there is no way to change it later
        assertTrue(token.taxLocked());
        assertEq(token.owner(), address(0));
        vm.roll(token.restrictionsEndBlock() + 1);
        vm.prank(deployer);
        vm.expectRevert(LaunchpadToken.TimelockNotExpired.selector);
        token.setInitialTaxConfig(100, 200, deployer);

        (uint16 buyTax, uint16 sellTax, ) = token.taxConfig();
        assertEq(buyTax, 0);
        assertEq(sellTax, 0);
    }

    function test_FactoryOwnershipTransfer_M03() public {
        address newOwner = address(0xABCD);
        // Step 1: propose
        factory.transferOwnership(newOwner);
        assertEq(factory.owner(), address(this));
        assertEq(factory.pendingOwner(), newOwner);

        // Random address cannot accept
        vm.prank(address(0xDEAD));
        vm.expectRevert(LaunchpadFactory.NoPendingOwner.selector);
        factory.acceptOwnership();

        // Step 2: candidate accepts
        vm.prank(newOwner);
        factory.acceptOwnership();
        assertEq(factory.owner(), newOwner);

        // Previous owner is locked out
        vm.expectRevert(LaunchpadFactory.Unauthorized.selector);
        factory.setLaunchFee(0.001 ether);

        // New owner can configure
        vm.prank(newOwner);
        factory.setLaunchFee(0.001 ether);
        assertEq(factory.launchFee(), 0.001 ether);
    }

    function test_ExcessEthRefundedOnLaunch_BUG10() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        uint256 excessAmount = 1 ether;
        uint256 fee = factory.launchFee();

        address testDeployer = address(0x7777);
        vm.deal(testDeployer, 10 ether);

        uint256 balanceBefore = testDeployer.balance;
        vm.prank(testDeployer);
        factory.launchToken{value: fee + excessAmount}(
            "Refund Token",
            "REF",
            "ipfs://ref",
            "Refund excess ETH test",
            socials,
            0
        );

        uint256 balanceAfter = testDeployer.balance;
        // Deployer should only have spent the launch fee, excess 1 ether is refunded
        assertEq(balanceBefore - balanceAfter, fee, "Only launchFee spent; excess was refunded");
    }

    function test_LiquidityLocker_RoutesFeesToHolderFeeDistributor() public {
        ILaunchpadToken.Socials memory socials = ILaunchpadToken.Socials("", "", "", "", "");
        vm.deal(deployer, 10 ether);
        vm.startPrank(deployer);
        (address tokenAddress, ) = factory.launchToken{value: factory.launchFee() + 0.1 ether}(
            "Dividend Redirect Token",
            "DRT",
            "ipfs://drt",
            "Testing locker to distributor",
            socials,
            0.1 ether
        );

        HolderFeeDistributor distributor = new HolderFeeDistributor(address(weth), address(locker));
        vm.stopPrank();
        vm.prank(address(factory));
        locker.setHolderFeeDistributor(address(distributor));
        vm.startPrank(deployer);

        // Redirect fees to distributor
        locker.setFeeRedirect(tokenAddress, address(distributor));
        vm.warp(block.timestamp + 49 hours);
        locker.acceptFeeRedirect(tokenAddress);

        // Fund position manager with fees
        weth.deposit{value: 1 ether}();
        weth.transfer(address(positionManager), 1 ether);
        vm.stopPrank();

        // Give deployer tokens and checkpoint in distributor
        deal(tokenAddress, deployer, 100_000_000 * 1e18);
        vm.prank(deployer);
        distributor.checkpoint(tokenAddress);

        // Claim fees
        vm.prank(address(distributor));
        locker.claimFees(tokenAddress);

        // Verify fees deposited into distributor
        assertEq(weth.balanceOf(address(distributor)), 0.7 ether);
        assertGt(distributor.earned(tokenAddress, deployer), 0);
    }
}
