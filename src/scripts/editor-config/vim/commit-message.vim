" Wrap commit message bodies at 72 columns, so that gq (eg, ggqG to fill
" the whole message) produces exactly what the commit-msg hook in
" src/scripts/git-hooks expects.
"
" Enable by adding this line to ~/.vimrc, with the path to your clone:
"     source /path/to/rescuezilla/src/scripts/editor-config/vim/commit-message.vim
" or by copying the autocmd line below into ~/.vimrc.
"
" Needs filetype detection, which 'syntax on' or 'filetype on' enables.
augroup rescuezilla_commit_message
  autocmd!
  autocmd FileType gitcommit setlocal textwidth=72
augroup END
