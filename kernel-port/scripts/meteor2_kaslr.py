from pathlib import Path


def apply(tree):
    path = Path(tree) / 'arch/arm64/kernel/pi/kaslr_early.c'
    source = path.read_text()
    include = '#include "pi.h"'
    hook = '#include "meteor2-kaslr.h"'
    old = """\t\t    !__arm64_rndr((unsigned long *)&seed))
\t\t\treturn 0;"""
    new = """\t\t    !__arm64_rndr((unsigned long *)&seed)) {
\t\t\tseed = meteor2_kaslr_seed(fdt);
\t\t\tif (!seed)
\t\t\t\treturn 0;
\t\t}"""
    if hook in source and new in source:
        return
    if source.count(include) != 1 or source.count(old) != 1 or hook in source:
        raise SystemExit('Unexpected arm64 KASLR code')
    path.write_text(source.replace(include, include + '\n' + hook).replace(old, new))


if __name__ == '__main__':
    apply('/k/linux')
