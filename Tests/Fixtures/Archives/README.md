# Archive fixtures (spec 050, T005)

Kept sample files for what the tests can't make themselves. Everything else (ZIP, 7z, tar and its compressions,
name encodings, damaged entries, bombs, `..` / absolute / link entries) is built in a temporary folder by
`ArchiveFixtures` in the test targets.

- `test_read_format_rar*.rar`, `test_rar_multivolume_single_file.part*.rar`: libarchive 3.8.1's own test files
  (`libarchive/test/*.rar.uu`, uudecoded), BSD-2-Clause, see `LICENSE-libarchive.txt`. RAR 4, RAR5, protected
  entries, protected names, Unicode names, a link, a 3-part archive. Nothing free can write RAR.
- `sevenzip-plain.7z`, `sevenzip-protected.7z` (password `fixture-pw`), `sevenzip-hidden.7z` (same password,
  names hidden): made once with 7-Zip 25.01's console program `7zr` built from the LZMA SDK 25.01 (public domain),
  from `hello.txt` ("hello from 7-Zip\n") and `folder/inner.txt` ("inside a folder\n"), dated 2024-01-02 03:04:05.
  They check that the app opens what 7-Zip makes (SC-005).
