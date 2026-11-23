namespace InsoleApi.Utils
{
    public sealed class STLManager(IConfiguration configuration)
    {
#if DEBUG
        private const string? DefaultBackupDirectory = null;
#else
        private const string DefaultBackupDirectory = @"C:\backup\stls";
#endif
        private readonly string _directory = Path.GetFullPath(configuration["StlStorage:Directory"]
            ?? Path.Combine(Directory.GetCurrentDirectory(), "wwwroot", "stls"));
        private readonly string? _backupDirectory = configuration["StlStorage:BackupDirectory"] ?? DefaultBackupDirectory;

        public async Task SaveAsync(string base64, string fileName)
        {
            if (!Guid.TryParse(fileName, out _))
                throw new ArgumentException("Expected an STL identifier.", nameof(fileName));

            var index = base64.IndexOf(',');
            if (index >= 0)
                base64 = base64[(index + 1)..];

            byte[] bytes = Convert.FromBase64String(base64);
            await WriteAtomicallyAsync(_directory, fileName, bytes);
            if (!string.IsNullOrEmpty(_backupDirectory))
                await WriteAtomicallyAsync(_backupDirectory, fileName, bytes);
        }

        public async Task<string?> ReadAsync(string fileName)
        {
            if (!Guid.TryParse(fileName, out _)) return null;

            try
            {
                await using var stream = new FileStream(Path.Combine(_directory, fileName), FileMode.Open,
                    FileAccess.Read, FileShare.Read | FileShare.Delete, bufferSize: 4096, useAsync: true);
                using var bytes = new MemoryStream();
                await stream.CopyToAsync(bytes);
                return Convert.ToBase64String(bytes.GetBuffer(), 0, checked((int)bytes.Length));
            }
            catch (FileNotFoundException) { return null; }
            catch (DirectoryNotFoundException) { return null; }
        }

        private static async Task WriteAtomicallyAsync(string directory, string fileName, byte[] bytes)
        {
            Directory.CreateDirectory(directory);
            var temporaryPath = Path.Combine(directory, $".{Guid.NewGuid():N}.tmp");
            try
            {
                await File.WriteAllBytesAsync(temporaryPath, bytes);
                File.Move(temporaryPath, Path.Combine(directory, fileName), overwrite: true);
            }
            finally
            {
                File.Delete(temporaryPath);
            }
        }
    }
}
