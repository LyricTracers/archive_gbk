import 'dart:convert';

import '../archive/archive.dart';
import '../archive/archive_file.dart';
import '../util/input_memory_stream.dart';
import '../util/input_stream.dart';
import 'zip/zip_directory.dart';

/// Decode a zip formatted buffer into an [Archive] object.
class ZipDecoder {
  late ZipDirectory directory;

  Archive decodeBytes(List<int> bytes,
          {bool verify = false,
          String? password,
          String? encoding,
          ArchiveCallback? callback}) =>
      decodeStream(InputMemoryStream(bytes),
          verify: verify,
          password: password,
          encoding: encoding,
          callback: callback);

  Archive decodeStream(InputStream input,
      {bool verify = false,
      String? password,
      String? encoding,
      ArchiveCallback? callback}) {
    // 如果没有指定编码，自动检测
    if (encoding == null) {
      encoding = _detectEncoding(input);
    }

    directory = ZipDirectory();
    directory.read(input, password: password, encoding: encoding);

    final archive = Archive();
    for (final zfh in directory.fileHeaders) {
      final zf = zfh.file!;

      // The attributes are stored in base 8
      final mode = zfh.externalFileAttributes;

      /*if (verify) {
        final stream = zf.getStream();
        final computedCrc = getCrc32(stream.toUint8List());
        if (computedCrc != zf.crc32) {
          throw ArchiveException('Invalid CRC for file in archive.');
        }
      }*/

      final entryMode = mode >> 16;

      var isDirectory = false;
      if (zfh.versionMadeBy >> 8 == 3) {
        final fileType = entryMode & 0xf000;
        // No determination can be made so we assume it's a file.)
        if (fileType == 0x8000 || fileType == 0x0000) {
          isDirectory = false;
        } else {
          isDirectory = true;
        }
      } else {
        isDirectory = zf.filename.endsWith('/') || zf.filename.endsWith('\\');
      }

      final filename = zf.filename;

      var entry = archive.find(filename);

      if (entry == null) {
        entry = isDirectory
            ? ArchiveFile.directory(filename)
            : ArchiveFile.file(filename, zf.uncompressedSize, zf);
        entry.compression = zf.compressionMethod;

        archive.add(entry);
      }

      entry.mode = entryMode;

      // see https://github.com/brendan-duncan/archive/issues/21
      // UNIX systems has a creator version of 3 decimal at 1 byte offset
      if (zfh.versionMadeBy >> 8 == 3) {
        final fileType = entry.mode & 0xf000;
        if (fileType == 0xa000) {
          final f = ArchiveFile.file(filename, zf.uncompressedSize, zf);
          f.compression = zf.compressionMethod;
          final bytes = f.readBytes();
          if (bytes != null) {
            entry.symbolicLink = utf8.decode(bytes);
          }
        }
      }

      entry
        ..crc32 = zf.crc32
        ..lastModTime = zf.lastModFileDate << 16 | zf.lastModFileTime;

      if (callback != null) {
        callback(entry);
      }
    }

    return archive;
  }

  /// 自动检测 ZIP 文件的编码
  ///
  /// ZIP 文件的 general purpose bit flag 字段中，第 11 位（0x800）表示文件名使用 UTF-8 编码
  /// 如果这个位没有设置，文件名可能使用本地编码（如 GBK）
  String _detectEncoding(InputStream input) {
    final originalPosition = input.position;

    try {
      // 查找 Central Directory
      final eocdSignature = 0x06054b50;
      final length = input.length;
      const bufferSize = 1024;
      final chunkSize = length < bufferSize ? length : bufferSize;

      var startPos = length - chunkSize;

      while (startPos >= 0) {
        input.setPosition(startPos);
        final chunk =
            InputMemoryStream(input.readBytes(chunkSize).toUint8List());
        for (var chunkPos = chunkSize - 4; chunkPos >= 0; --chunkPos) {
          chunk.setPosition(chunkPos);
          final sig = chunk.readUint32();
          if (sig == eocdSignature) {
            // 找到 End of Central Directory Record
            final eocdPos = startPos + chunkPos;
            input.setPosition(eocdPos + 16); // 跳过前面 16 个字节
            final centralDirectoryOffset = input.readUint32();

            // 读取 Central Directory
            input.setPosition(centralDirectoryOffset);
            final sig = input.readUint32();
            if (sig == 0x02014b50) {
              // 跳过 versionMadeBy (2 bytes)
              input.skip(2);
              // 跳过 versionNeededToExtract (2 bytes)
              input.skip(2);
              // 读取 general purpose bit flag (2 bytes)
              final flags = input.readUint16();

              // 恢复原始位置
              input.setPosition(originalPosition);

              // 检查第 11 位（0x800）
              if (flags & 0x800 != 0) {
                return 'utf8';
              } else {
                return 'gbk';
              }
            }
          }
        }
        if (startPos > 0 && startPos < chunkSize) {
          startPos = 0;
        } else {
          startPos -= chunkSize;
        }
      }
    } catch (e) {
      // 检测失败，使用默认编码
      print('检测 ZIP 编码失败: $e');
    } finally {
      input.setPosition(originalPosition);
    }

    // 默认使用 GBK 编码（适用于中文 ZIP 文件）
    return 'gbk';
  }
}
