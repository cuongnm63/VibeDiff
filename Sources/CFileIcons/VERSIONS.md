# File icons

`icons.bin` holds the icons and the rules for names of [Atom Material Icons](https://plugins.jetbrains.com/plugin/10044-atom-material-icons),
from https://github.com/AtomMaterialUI/iconGenerator at commit `c5bfd2b69138b7dfff31b44b638f561967a2c87f` (2026-12-02), MIT license
(`LICENSES/atom-material-icons.txt`).

Left out: comments, `data-` attributes, the icons of the IDE itself, and the few drawings over 20 KB.

To update: check out that repository, then

```bash
python3 -I Resources/pack-file-icons.py <checkout>
```
