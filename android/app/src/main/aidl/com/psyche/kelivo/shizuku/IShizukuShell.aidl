package com.psyche.kelivo.shizuku;

/**
 * Runs inside the Shizuku user service process (uid 2000 when Shizuku was
 * started through adb, uid 0 when it was started as root).
 */
interface IShizukuShell {
    String exec(String command, int timeoutMs);

    /** Shizuku calls destroy() with transaction code 16777115. */
    void destroy() = 16777114;
}
