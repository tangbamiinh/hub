package com.psyche.kelivo.shizuku;

/**
 * Runs inside the Shizuku user service process (uid 2000 when Shizuku was
 * started through adb, uid 0 when it was started as root).
 *
 * AIDL needs ids on every method once one is stated: exec is 1 and destroy is
 * 16777114 (Shizuku calls the destroyer at 16777115).
 */
interface IShizukuShell {
    String exec(String command, int timeoutMs) = 1;

    void destroy() = 16777114;
}
