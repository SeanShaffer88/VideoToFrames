using System;
using System.IO;
using System.Runtime.InteropServices;
using System.Runtime.ExceptionServices;
using System.Threading;
using System.Security.Cryptography;

namespace VideoToFrames
{
    public static class SourceRecycler
    {
        private static readonly Guid RecycleBin = new Guid("B7534046-3ECB-4C18-BE4E-64CD4CB7D6AC");
        private static readonly Guid Transfer = new Guid("D5E346A1-F753-4932-B403-4574800E2498");

        [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface IShellItem
        {
            [PreserveSig] int BindToHandler(IntPtr binding, ref Guid handler, ref Guid iid,
                [MarshalAs(UnmanagedType.Interface)] out ITransferSource source);
        }

        [ComImport, Guid("00ADB003-BDE9-45C6-8E29-D09F9353E108"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        private interface ITransferSource
        {
            // Unused entries preserve the Windows SDK vtable layout.
            [PreserveSig] int Advise(IntPtr sink, out uint cookie);
            [PreserveSig] int Unadvise(uint cookie);
            [PreserveSig] int SetProperties(IntPtr properties);
            [PreserveSig] int OpenItem(IShellItem item, uint flags, ref Guid iid, out IntPtr resource);
            [PreserveSig] int MoveItem(IShellItem item, IShellItem folder,
                [MarshalAs(UnmanagedType.LPWStr)] string name, uint flags, out IShellItem moved);
            [PreserveSig] int RecycleItem(IShellItem item, IShellItem recycleFolder, uint flags, out IShellItem recycled);
        }

        [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
        private static extern int SHCreateItemFromParsingName(string path, IntPtr binding, ref Guid iid, out IShellItem item);

        [DllImport("shell32.dll", ExactSpelling = true)]
        private static extern int SHGetKnownFolderItem(ref Guid folder, uint flags, IntPtr token, ref Guid iid, out IShellItem item);

        public static void Recycle(string source, string expectedSha256)
        {
            if (Thread.CurrentThread.GetApartmentState() == ApartmentState.STA) {
                RecycleInSta(source, expectedSha256);
                return;
            }
            ExceptionDispatchInfo failure = null;
            var sta = new Thread(() => {
                try { RecycleInSta(source, expectedSha256); }
                catch (Exception error) { failure = ExceptionDispatchInfo.Capture(error); }
            });
            sta.SetApartmentState(ApartmentState.STA);
            sta.Start();
            sta.Join();
            if (failure != null) failure.Throw();
        }

        private static void RecycleInSta(string source, string expectedSha256)
        {
            string path = Path.GetFullPath(source);
            if (path.StartsWith(@"\\", StringComparison.Ordinal) ||
                new DriveInfo(Path.GetPathRoot(path)).DriveType != DriveType.Fixed)
                throw new IOException("The source must be on a fixed local drive to use the Recycle Bin.");
            const FileAttributes link = FileAttributes.ReparsePoint;
            if ((File.GetAttributes(path) & (link | FileAttributes.Directory)) != 0)
                throw new IOException("The source is not a regular file.");
            string folder = Path.GetDirectoryName(path);
            for (var current = new DirectoryInfo(folder); current != null; current = current.Parent)
                if ((current.Attributes & link) != 0) throw new IOException("The source is in a linked folder.");

            // Deny writes until the operation completes. Permit the shell to move the file.
            using (var check = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.Read | FileShare.Delete))
            using (var sha = SHA256.Create()) {
                string actual = BitConverter.ToString(sha.ComputeHash(check)).Replace("-", "");
                if (!String.Equals(actual, expectedSha256, StringComparison.OrdinalIgnoreCase))
                    throw new IOException("The source changed after extraction.");

                IShellItem item = null, parent = null, bin = null, moved = null;
                ITransferSource service = null;
                try {
                    Guid itemId = typeof(IShellItem).GUID, binId = RecycleBin, method = Transfer;
                    Guid serviceId = typeof(ITransferSource).GUID;
                    Require(SHCreateItemFromParsingName(path, IntPtr.Zero, ref itemId, out item));
                    Require(SHCreateItemFromParsingName(folder, IntPtr.Zero, ref itemId, out parent));
                    Require(SHGetKnownFolderItem(ref binId, 0, IntPtr.Zero, ref itemId, out bin));
                    Require(parent.BindToHandler(IntPtr.Zero, ref method, ref serviceId, out service));

                    // Use the recycle-only method. Do not use RemoveItem, Shell delete, or File.Delete.
                    const int ShellMovedWithoutChildren = 0x00270008;
                    int result = service.RecycleItem(item, bin, 0, out moved);
                    if (result != ShellMovedWithoutChildren) Require(result);
                    if (moved == null || File.Exists(path))
                        throw new IOException("Windows did not confirm that the source went to the Recycle Bin.");
                } finally {
                    Release(moved);
                    Release(service);
                    Release(bin);
                    Release(parent);
                    Release(item);
                }
            }
        }

        private static void Require(int result)
        {
            if (result != 0) throw new IOException("The Windows Recycle Bin did not accept the source (0x" +
                unchecked((uint)result).ToString("X8") + ").");
        }

        private static void Release(object value)
        {
            if (value != null && Marshal.IsComObject(value)) Marshal.ReleaseComObject(value);
        }
    }
}
