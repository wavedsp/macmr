# Third-Party Notices

MacMR is licensed under the MIT License; see `LICENSE`. It includes or
derives from the following third-party material.

## MD4C

MacMR statically links the MD4C Markdown parser (v0.6.0,
https://github.com/mity/md4c, commit 7fc1815a5eeba2af7d6120a76202bf59f3b6e6e4, the
same pin as WinMDV).

```text
# The MIT License (MIT)

Copyright © 2016-2026 Martin Mitáš

Permission is hereby granted, free of charge, to any person obtaining a
copy of this software and associated documentation files (the “Software”),
to deal in the Software without restriction, including without limitation
the rights to use, copy, modify, merge, publish, distribute, sublicense,
and/or sell copies of the Software, and to permit persons to whom the
Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included
in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED “AS IS”, WITHOUT WARRANTY OF ANY KIND, EXPRESS
OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL
THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING
FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS
IN THE SOFTWARE.
```

## WinMDV

MacMR grew out of MacMDV, the macOS port of WinMDV (MD File Viewer for
Windows), by the same author and under the same MIT License; its application icon is WinMDV's artwork,
unchanged.

## PDFKit

PDF files are displayed with Apple's PDFKit, a macOS system framework that
is linked, not shipped. MacMR includes no PDF library or third-party PDF
code.

## MarkText Ayu colour palettes

MacMR's Ayu Dark and Ayu Light colour schemes use colour values adapted from
MarkText's Ayu Dark and Ayu Light themes (https://github.com/marktext/marktext). No MarkText source code
is included.

```text
MIT License

Copyright (c) 2017-present Luo Ran
Copyright (c) 2018-present MarkText Contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## CC-CEDICT

MacMR ships the CC-CEDICT Chinese-English dictionary unmodified, as
`cedict_ts.u8` in `MacMR.app/Contents/Resources`, for its translation popup. CC-CEDICT is
maintained by MDBG and its contributors
(https://www.mdbg.net/chinese/dictionary?page=cc-cedict) and is licensed under
the Creative Commons Attribution-ShareAlike 4.0 International License
(https://creativecommons.org/licenses/by-sa/4.0/). The dictionary file keeps
its own header naming the licence and the original CEDICT. The licence covers the
dictionary only, not MacMR's code, which reads the file at run time.

## jieba word counts

MacMR ships `dict.txt` from jieba (https://github.com/fxsjy/jieba, commit
dafc73425e618c1a0d562f84362b46bedf579bdb) unmodified, as `jieba_dict.txt`
in `MacMR.app/Contents/Resources`. Its word counts order the Chinese words shown for an English word.

```text
The MIT License (MIT)

Copyright (c) 2013 Sun Junyi

Permission is hereby granted, free of charge, to any person obtaining a copy of
this software and associated documentation files (the "Software"), to deal in
the Software without restriction, including without limitation the rights to
use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of
the Software, and to permit persons to whom the Software is furnished to do so,
subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS
FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR
COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER
IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN
CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
```
