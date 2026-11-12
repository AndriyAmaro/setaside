// SPDX-License-Identifier: MIT
pragma solidity ^0.8.29;

/// @title Calendar
/// @notice Months as yyyymm numbers (202611 is November 2026) and their UTC timestamps, from 1970 on. The day
///         arithmetic is Howard Hinnant's days_from_civil and civil_from_days, which handle leap years exactly.
library Calendar {
    /// @notice The month (yyyymm, UTC) that `timestamp` falls in.
    function monthOf(uint256 timestamp) internal pure returns (uint256) {
        (uint256 y, uint256 m) = _civil(timestamp / 1 days);
        return y * 100 + m;
    }

    /// @notice 00:00 UTC on `day` of month `yyyymm`.
    function at(uint256 yyyymm, uint256 day) internal pure returns (uint256) {
        return _days(yyyymm / 100, yyyymm % 100, day) * 1 days;
    }

    function next(uint256 yyyymm) internal pure returns (uint256) {
        return yyyymm % 100 == 12 ? (yyyymm / 100 + 1) * 100 + 1 : yyyymm + 1;
    }

    function previous(uint256 yyyymm) internal pure returns (uint256) {
        return yyyymm % 100 == 1 ? (yyyymm / 100 - 1) * 100 + 12 : yyyymm - 1;
    }

    function _days(uint256 y, uint256 m, uint256 d) private pure returns (uint256) {
        if (m <= 2) y -= 1;
        uint256 era = y / 400;
        uint256 yoe = y - era * 400;
        uint256 doy = (153 * (m > 2 ? m - 3 : m + 9) + 2) / 5 + d - 1;
        uint256 doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
        return era * 146_097 + doe - 719_468;
    }

    function _civil(uint256 z) private pure returns (uint256 y, uint256 m) {
        z += 719_468;
        uint256 era = z / 146_097;
        uint256 doe = z - era * 146_097;
        uint256 yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
        uint256 doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        uint256 mp = (5 * doy + 2) / 153;
        m = mp < 10 ? mp + 3 : mp - 9;
        y = yoe + era * 400 + (m <= 2 ? 1 : 0);
    }
}
