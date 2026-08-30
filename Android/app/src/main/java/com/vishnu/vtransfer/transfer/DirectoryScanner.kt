package com.vishnu.vtransfer.transfer

import android.content.Context
import android.net.Uri
import android.provider.OpenableColumns
import java.io.File

data class ScannedFileItem(
    val file: File?,
    val uri: Uri?,
    val name: String,
    val relativePath: String,
    val totalSizeBytes: Long,
    val isDirectory: Boolean
)

object DirectoryScanner {
    fun scan(files: List<File>): List<ScannedFileItem> {
        val result = mutableListOf<ScannedFileItem>()
        for (rootFile in files) {
            if (!rootFile.exists()) continue
            if (rootFile.isDirectory) {
                val baseFolder = rootFile.name
                rootFile.walkTopDown().forEach { file ->
                    val relativePath = baseFolder + "/" + file.absolutePath.substringAfter(rootFile.absolutePath).removePrefix("/")
                    result.add(
                        ScannedFileItem(
                            file = file,
                            uri = null,
                            name = file.name,
                            relativePath = relativePath,
                            totalSizeBytes = if (file.isDirectory) 0 else file.length(),
                            isDirectory = file.isDirectory
                        )
                    )
                }
            } else {
                result.add(
                    ScannedFileItem(
                        file = rootFile,
                        uri = null,
                        name = rootFile.name,
                        relativePath = rootFile.name,
                        totalSizeBytes = rootFile.length(),
                        isDirectory = false
                    )
                )
            }
        }
        return result
    }

    fun getUriMetadata(context: Context, uri: Uri): ScannedFileItem? {
        val cursor = context.contentResolver.query(uri, null, null, null, null) ?: return null
        cursor.use {
            if (it.moveToFirst()) {
                val nameIndex = it.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIndex = it.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIndex != -1) it.getString(nameIndex) else "file"
                val size = if (sizeIndex != -1) it.getLong(sizeIndex) else 0L
                return ScannedFileItem(
                    file = null,
                    uri = uri,
                    name = name,
                    relativePath = name,
                    totalSizeBytes = size,
                    isDirectory = false
                )
            }
        }
        return null
    }
}
