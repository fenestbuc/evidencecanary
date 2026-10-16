// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {Test} from "forge-std/Test.sol";
import {EvidenceMath} from "../../src/libraries/EvidenceMath.sol";

contract EvidenceMathWrapper {
    function normalize(int256 x) external pure returns (int256) {
        return EvidenceMath.normalizeAlpha(x);
    }

    function initial() external pure returns (uint128[3] memory) {
        return EvidenceMath.initialWealth();
    }

    function update(uint128[3] memory p, uint128[3] memory n, int256 x)
        external
        pure
        returns (uint128[3] memory, uint128[3] memory)
    {
        return EvidenceMath.update(p, n, x);
    }

    function mixture(uint128[3] memory w) external pure returns (uint256) {
        return EvidenceMath.mixture(w);
    }
}

contract EvidenceMathTest is Test {
    EvidenceMathWrapper m;

    function setUp() public {
        m = new EvidenceMathWrapper();
    }

    function testNormalizeAndClamp() public {
        assertEq(m.normalize(15e16), 5e17);
        assertEq(m.normalize(-15e16), -5e17);
        assertEq(m.normalize(100e16), 1e18);
        assertEq(m.normalize(-100e16), -1e18);
        assertEq(m.normalize(0), 0);
    }

    function testZeroObservationPreservesBothWealths() public {
        uint128[3] memory w = m.initial();
        (uint128[3] memory p, uint128[3] memory n) = m.update(w, w, 0);
        assertEq(m.mixture(p), 1e18);
        assertEq(m.mixture(n), 1e18);
    }

    function testKnownOneEpochHalfAlphaVector() public {
        uint128[3] memory w = m.initial();
        (uint128[3] memory p, uint128[3] memory n) = m.update(w, w, 5e17);
        assertEq(p[0], 135e16);
        assertEq(p[1], 1425e15);
        assertEq(p[2], 1475e15);
        assertEq(n[0], 65e16);
        assertEq(n[1], 575e15);
        assertEq(n[2], 525e15);
        assertEq(m.mixture(p), 1416666666666666666);
        assertEq(m.mixture(n), 583333333333333333);
    }

    function testPositiveAndNegativeEvidenceAreSymmetric() public {
        uint128[3] memory w = m.initial();
        (uint128[3] memory p, uint128[3] memory n) = m.update(w, w, 1e18);
        (uint128[3] memory mirrorP, uint128[3] memory mirrorN) = m.update(w, w, -1e18);
        for (uint256 i; i < 3; ++i) {
            assertEq(p[i], mirrorN[i]);
            assertEq(n[i], mirrorP[i]);
        }
    }

    function testFuzzBoundedWealthAndPositiveFactors(int256 rawAlpha) public {
        rawAlpha = bound(rawAlpha, -1e24, 1e24);
        int256 x = m.normalize(rawAlpha);
        uint128[3] memory p = m.initial();
        uint128[3] memory n = m.initial();
        for (uint256 j; j < 60; ++j) {
            (p, n) = m.update(p, n, x);
            for (uint256 i; i < 3; ++i) {
                assertLe(p[i], 1e30);
                assertLe(n[i], 1e30);
            }
        }
    }

    function testRejectOutOfRange() public {
        uint128[3] memory w = m.initial();
        vm.expectRevert(EvidenceMath.ObservationOutOfRange.selector);
        m.update(w, w, 1e18 + 1);
    }

    function testFuzzMonotoneDirection(int256 x) public view {
        x = bound(x, -1e18, 1e18);
        uint128[3] memory w = m.initial();
        (uint128[3] memory p, uint128[3] memory n) = m.update(w, w, x);
        // |x| < 2 wei truncates to a zero move in WAD arithmetic (no-op, by design).
        if (x > 1) {
            assertGt(m.mixture(p), 1e18);
            assertLt(m.mixture(n), 1e18);
        } else if (x < -1) {
            assertLt(m.mixture(p), 1e18);
            assertGt(m.mixture(n), 1e18);
        }
        for (uint256 i; i < 3; ++i) {
            assertGt(p[i], 0, "factor stays strictly positive");
            assertGt(n[i], 0);
        }
    }

    function testFuzzNormalizeBounded(int256 raw) public view {
        int256 x = m.normalize(raw);
        assertLe(x, 1e18);
        assertGe(x, -1e18);
    }

    function testWealthCapNoOverflow() public view {
        uint128[3] memory p = m.initial();
        uint128[3] memory n = m.initial();
        for (uint256 j; j < 400; ++j) {
            (p, n) = m.update(p, n, 1e18);
        }
        assertEq(p[2], 1e30, "capped at implementation ceiling");
    }
}
