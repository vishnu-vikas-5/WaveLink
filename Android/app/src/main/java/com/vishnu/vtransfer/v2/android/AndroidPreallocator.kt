package com.vishnu.vtransfer.v2.android

import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import com.vishnu.vtransfer.v2.Preallocator
import java.io.IOException

/** Really reserves the blocks (posix_fallocate), so a full disk fails at accept time, not at 95%. */
val AndroidPreallocator = Preallocator { raf, size ->
    try {
        Os.posix_fallocate(raf.fd, 0, size)
    } catch (e: ErrnoException) {
        if (e.errno == OsConstants.ENOSPC) throw IOException("ENOSPC: No space left on device", e)
        // Some file systems do not support fallocate; fall back to a sparse file.
        if (e.errno == OsConstants.EOPNOTSUPP || e.errno == OsConstants.ENOSYS) raf.setLength(size) else throw IOException(e)
    }
}
