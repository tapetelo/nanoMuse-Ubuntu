package io.github.nanomuse.sandbox

import android.content.Context
import android.content.SharedPreferences
import android.content.pm.ApplicationInfo
import android.content.res.AssetManager
import com.openminis.app.R
import com.openminis.app.sandbox.RootfsInstallState
import com.openminis.app.sandbox.RootfsManager
import kotlinx.coroutines.runBlocking
import org.junit.Assert.*
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.mockito.Mockito.*
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileNotFoundException
import java.nio.file.Files
import java.nio.file.LinkOption.NOFOLLOW_LINKS
import java.nio.file.Paths

class RootfsRecoveryTest {
    @get:Rule val tmp = TemporaryFolder()
    private val assets = mock(AssetManager::class.java)
    private lateinit var manager: RootfsManager
    private lateinit var root: File

    @Before fun setUp() {
        val context = mock(Context::class.java)
        `when`(context.filesDir).thenReturn(tmp.newFolder("files"))
        `when`(context.applicationInfo).thenReturn(ApplicationInfo().apply {
            nativeLibraryDir = tmp.newFolder("native").absolutePath
        })
        `when`(context.assets).thenReturn(assets)
        `when`(context.getString(R.string.nm_sandbox_proot_missing)).thenReturn("not found")
        `when`(context.getString(R.string.nm_sandbox_proot_not_executable)).thenReturn("not executable")
        val preferences = mock(SharedPreferences::class.java)
        `when`(preferences.edit()).thenReturn(mock(SharedPreferences.Editor::class.java, RETURNS_SELF))
        `when`(context.getSharedPreferences("mirror_settings", Context.MODE_PRIVATE)).thenReturn(preferences)
        val ctor = RootfsManager::class.java.getDeclaredConstructor(Context::class.java)
        ctor.isAccessible = true
        manager = ctor.newInstance(context)
        root = manager.rootfsDir.apply { mkdirs() }
        root.resolve(".arch").writeText("ubuntu-24.04-aarch64")
        root.resolve("etc").mkdirs()
        root.resolve("etc/os-release").writeText("ID=ubuntu\n")
        `when`(assets.open("ubuntu-rootfs.tar.gz")).thenThrow(FileNotFoundException())
    }

    @Test fun completeFirstInstallOpensTheTarOnce(): Unit = runBlocking {
        root.resolve(".arch").delete()
        `when`(assets.open("ubuntu-rootfs.tar")).thenAnswer { bundledTar().inputStream() }
        manager.installIfNeeded()
        assertEquals("ubuntu-24.04-aarch64", root.resolve(".arch").readText())
        verify(assets, times(1)).open("ubuntu-rootfs.tar")
    }

    @Test fun firstInstallKeepsTheMarkerAbsentIfTheShellCannotBeRecovered() {
        root.resolve(".arch").delete()
        `when`(assets.open("ubuntu-rootfs.tar")).thenAnswer { bundledTar(includeShell = false).inputStream() }
        assertThrows(java.io.IOException::class.java) { runBlocking { manager.installIfNeeded() } }
        assertFalse(root.resolve(".arch").exists())
        assertTrue(manager.installState.value is RootfsInstallState.Failed)
        verify(assets, times(2)).open("ubuntu-rootfs.tar")
    }

    @Test fun repairsTheShellAndDependenciesInAnInstalledRootfs(): Unit = runBlocking {
        val previousLib = root.resolve("usr/lib/aarch64-linux-gnu/libc.so.6")
        previousLib.parentFile!!.mkdirs()
        previousLib.writeText("upgraded libc")
        root.resolve("keep").writeText("user data")
        `when`(assets.open("ubuntu-rootfs.tar")).thenAnswer { bundledTar().inputStream() }
        manager.installIfNeeded()
        assertEquals("dash", Files.readSymbolicLink(root.resolve("bin/sh").toPath()).toString())
        assertEquals(
            "aarch64-linux-gnu/ld-linux-aarch64.so.1",
            Files.readSymbolicLink(root.resolve("lib/ld-linux-aarch64.so.1").toPath()).toString(),
        )
        assertEquals("bash", root.resolve("bin/bash").readText())
        assertTrue(root.resolve("bin/bash").canExecute())
        assertEquals("ld", root.resolve("usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1").readText())
        assertEquals("upgraded libc", previousLib.readText())
        assertEquals("user data", root.resolve("keep").readText())
        manager.installIfNeeded()
        verify(assets, times(1)).open("ubuntu-rootfs.tar")
    }

    @Test fun repairsBehindAnAbsoluteGuestDirectoryLink(): Unit = runBlocking {
        val relocated = root.resolve("guest-bin").apply { mkdirs() }
        Files.createSymbolicLink(root.resolve("bin").toPath(), Paths.get("/guest-bin"))
        Files.createSymbolicLink(relocated.resolve("sh").toPath(), Paths.get("/bin/dash"))
        `when`(assets.open("ubuntu-rootfs.tar")).thenAnswer { bundledTar().inputStream() }
        manager.installIfNeeded()
        assertEquals("dash", relocated.resolve("dash").readText())
        assertEquals("ld", root.resolve("usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1").readText())
    }

    @Test fun leavesAReplacementShellAlone(): Unit = runBlocking {
        val bash = root.resolve("bin/bash")
        bash.parentFile!!.mkdirs()
        bash.writeText("custom shell")
        bash.setExecutable(true)
        // The glibc bootstrap files a working replacement shell still needs.
        val loader = root.resolve("lib/aarch64-linux-gnu/ld-linux-aarch64.so.1")
        loader.parentFile!!.mkdirs()
        loader.writeText("ld")
        root.resolve("lib/aarch64-linux-gnu/libc.so.6").writeText("libc")
        Files.createSymbolicLink(
            root.resolve("lib/ld-linux-aarch64.so.1").toPath(),
            Paths.get("aarch64-linux-gnu/ld-linux-aarch64.so.1"),
        )
        val sh = root.resolve("bin/sh").toPath()
        Files.createSymbolicLink(sh, Paths.get("/bin/bash"))
        manager.installIfNeeded()
        assertEquals("/bin/bash", Files.readSymbolicLink(sh).toString())
        assertFalse(root.resolve("usr/bin/dash").exists())
        verify(assets, never()).open(anyString())
    }

    @Test fun truncatedArchiveCanBeRetriedWithoutPublishingAPartialProgram(): Unit = runBlocking {
        val tar = bundledTar()
        `when`(assets.open("ubuntu-rootfs.tar")).thenReturn(
            tar.copyOf(514).inputStream(), tar.inputStream(),
        )
        assertThrows(java.io.EOFException::class.java) { runBlocking { manager.installIfNeeded() } }
        assertTrue(manager.installState.value is RootfsInstallState.Failed)
        assertFalse(Files.exists(root.resolve("bin/sh").toPath(), NOFOLLOW_LINKS))
        assertFalse(root.resolve("usr/bin/bash").exists())
        manager.installIfNeeded()
        assertEquals("bash", root.resolve("usr/bin/bash").readText())
    }

    @Test fun keepsAFileInstalledByTheGuestDuringRepair() {
        val bash = root.resolve("usr/bin/bash")
        UbuntuShellFiles.restoreMissing(root) { staging, names ->
            for (name in names) {
                val entry = staging.resolve(name)
                entry.parentFile!!.mkdirs()
                entry.writeText("packaged")
            }
            bash.parentFile!!.mkdirs()
            bash.writeText("concurrent guest install")
        }
        assertEquals("concurrent guest install", bash.readText())
    }

    @Test fun nativeBinaryErrorsDistinguishMissingAndNonExecutable() {
        fun error() = assertThrows(IllegalStateException::class.java) {
            runBlocking { manager.installProotIfNeeded() }
        }.message.orEmpty()
        assertTrue(error().contains("not found"))
        manager.prootBinary.writeText("test")
        assertTrue(error().contains("not executable"))
    }

    // A POSIX tar with the bootstrap members and link targets of the shipped Ubuntu image
    // (merged-usr: bin -> usr/bin, lib -> usr/lib, sh -> dash).
    private fun bundledTar(includeShell: Boolean = true): ByteArray {
        val tar = ByteArrayOutputStream()
        fun entry(name: String, content: String, link: String = "") {
            val header = ByteArray(512)
            "./$name".toByteArray().copyInto(header)
            "0000755".toByteArray().copyInto(header, 100)
            content.length.toString(8).toByteArray().copyInto(header, 124)
            header[156] = (if (link.isEmpty()) '0' else '2').code.toByte()
            link.toByteArray().copyInto(header, 157)
            tar.write(header)
            tar.write(content.toByteArray())
            tar.write(ByteArray((512 - content.length % 512) % 512))
        }
        // bash first: the truncated-archive test cuts the tar inside
        // this entry's data and expects an EOF, not a missing member.
        entry("usr/bin/bash", "bash")
        entry("usr/bin/dash", "dash")
        if (includeShell) entry("usr/bin/sh", "", "dash")
        entry("usr/lib/ld-linux-aarch64.so.1", "", "aarch64-linux-gnu/ld-linux-aarch64.so.1")
        entry("usr/lib/aarch64-linux-gnu/ld-linux-aarch64.so.1", "ld")
        entry("usr/lib/aarch64-linux-gnu/libc.so.6", "libc")
        entry("bin", "", "usr/bin")
        entry("lib", "", "usr/lib")
        entry("usr/lib/os-release", "ID=ubuntu\n")
        entry("etc/os-release", "", "../usr/lib/os-release")
        entry("keep", "packaged default")
        tar.write(ByteArray(1024))
        return tar.toByteArray()
    }
}
