package io.github.nanomuse.sandbox

import java.io.File
import java.io.IOException
import java.nio.file.FileAlreadyExistsException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Path

/** Restore the bundled Ubuntu shell without overwriting installed packages or user files. */
internal object UbuntuShellFiles {
    // Guest paths that must exist for /bin/sh (dash) and /bin/bash to run.
    // Ubuntu uses merged-usr: bin -> usr/bin, lib -> usr/lib, and the
    // glibc loader lives in lib/aarch64-linux-gnu/.
    private data class BootstrapFile(val guestPath: String, val tarNames: List<String>)

    private val bash = BootstrapFile("bin/bash", listOf("usr/bin/bash", "bin/bash"))
    private val dash = BootstrapFile("bin/dash", listOf("usr/bin/dash", "bin/dash"))
    private val sh = BootstrapFile("bin/sh", listOf("usr/bin/sh", "bin/sh"))
    private val loader = BootstrapFile(
        "lib/aarch64-linux-gnu/ld-linux-aarch64.so.1",
        listOf(
            "usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1",
            "lib/aarch64-linux-gnu/ld-linux-aarch64.so.1",
        ),
    )
    private val libc = BootstrapFile(
        "lib/aarch64-linux-gnu/libc.so.6",
        listOf("usr/lib/aarch64-linux-gnu/libc.so.6", "lib/aarch64-linux-gnu/libc.so.6"),
    )
    private val loaderLink = BootstrapFile(
        "lib/ld-linux-aarch64.so.1",
        listOf("usr/lib/ld-linux-aarch64.so.1", "lib/ld-linux-aarch64.so.1"),
    )
    private val all = listOf(bash, dash, sh, loader, libc, loaderLink)

    fun restoreMissing(rootfs: File, extract: (File, Set<String>) -> Unit) {
        val root = rootfs.toPath()
        val shell = guestFile(root, sh.guestPath)
        val required = mutableListOf<BootstrapFile>()
        if (Files.exists(shell, NOFOLLOW_LINKS)) {
            if (!Files.isSymbolicLink(shell)) return // a replacement shell file: leave it alone
            when (Files.readSymbolicLink(shell).toString()) {
                // Ubuntu defaults: sh -> dash. Require the interpreter it
                // points at plus the glibc bootstrap files.
                "dash", "/bin/dash", "/usr/bin/dash" -> required += listOf(dash, loader, libc, loaderLink)
                "bash", "/bin/bash", "/usr/bin/bash" -> required += listOf(bash, loader, libc, loaderLink)
                // A legacy Alpine link (or anything else) cannot run in an
                // Ubuntu rootfs: replace sh and require the full set.
                else -> {
                    Files.delete(shell)
                    required += all
                }
            }
        } else {
            required += all
        }

        val missing = required.associateWith { guestFile(root, it.guestPath) }
            .filterValues { Files.notExists(it, NOFOLLOW_LINKS) }
        if (missing.isEmpty()) return

        val staging = Files.createTempDirectory(root.parent, ".shell-repair-")
        try {
            extract(staging.toFile(), missing.keys.flatMap { it.tarNames }.toSet())
            for ((file, destination) in missing) {
                val source = file.tarNames
                    .map { staging.resolve(it) }
                    .firstOrNull { Files.exists(it, NOFOLLOW_LINKS) }
                    ?: throw IOException("Bundled rootfs has no ${file.guestPath}")
                Files.createDirectories(destination.parent)
                try {
                    // link(2) publishes complete file contents and fails if someone created it first.
                    if (Files.isSymbolicLink(source)) {
                        Files.createSymbolicLink(destination, Files.readSymbolicLink(source))
                    } else {
                        Files.createLink(destination, source)
                    }
                } catch (_: FileAlreadyExistsException) {
                    // A concurrent guest install has supplied this path.
                }
            }
        } finally {
            Files.walk(staging).use { paths ->
                paths.sorted(Comparator.reverseOrder()).forEach { Files.delete(it) }
            }
        }
    }

    /** Resolve a guest path, interpreting directory symlinks inside the guest. */
    private fun guestFile(root: Path, guestPath: String): Path {
        val parts = guestPath.split('/')
        val dir = guestDirectory(root, parts.dropLast(1).joinToString("/"))
        return dir.resolve(parts.last())
    }

    /** Interpret directory symlinks inside the guest even when they start with a slash. */
    private fun guestDirectory(root: Path, directory: String): Path {
        if (directory.isEmpty()) return root
        val pending = ArrayDeque(listOf(directory))
        var location = root
        var links = 0
        while (pending.isNotEmpty()) {
            when (val part = pending.removeFirst()) {
                "." -> continue
                ".." -> if (location != root) location = location.parent
                else -> {
                    location = location.resolve(part)
                    if (Files.isSymbolicLink(location)) {
                        if (++links > 40) throw IOException("Too many symlinks resolving /$directory")
                        val target = Files.readSymbolicLink(location)
                        location = if (target.isAbsolute) root else location.parent
                        target.toList().asReversed().forEach { pending.addFirst(it.toString()) }
                    }
                }
            }
        }
        return location
    }
}
