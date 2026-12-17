#ifndef VIBEDIFF_TREE_SITTER_GRAMMARS_H_
#define VIBEDIFF_TREE_SITTER_GRAMMARS_H_

#include "api.h"

const TSLanguage *tree_sitter_javascript(void);
const TSLanguage *tree_sitter_typescript(void);
const TSLanguage *tree_sitter_tsx(void);
const TSLanguage *tree_sitter_json(void);
const TSLanguage *tree_sitter_css(void);
const TSLanguage *tree_sitter_scss(void);

#endif
