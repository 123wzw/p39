"=============================================================================
" plugin/gitblame.vim
" GitBlameLine - :GitBlameLine 命令定义与默认键位映射
"   - 异步（job_start / jobstart），不阻塞 UI
"   - 光标停留自动触发（debounce 300ms）
"=============================================================================

if exists('g:loaded_gitblame')
    finish
endif
let g:loaded_gitblame = 1

" 默认显示模式: 'statusline' | 'float'
if !exists('g:gitblame_mode')
    let g:gitblame_mode = 'statusline'
endif

" 自动触发：光标停留后是否自动查询
if !exists('g:gitblame_auto')
    let g:gitblame_auto = 1
endif

" debounce 延迟（毫秒）：光标停止移动多久后开始查询
if !exists('g:gitblame_debounce_ms')
    let g:gitblame_debounce_ms = 300
endif

" 自动触发的显示模式：'statusline' | 'float' | '' (与 g:gitblame_mode 相同)
if !exists('g:gitblame_auto_mode')
    let g:gitblame_auto_mode = ''
endif

" 默认键位映射（可通过设置 g:gitblame_no_mappings 关闭）
if !exists('g:gitblame_no_mappings')
    nnoremap <silent> <Leader>gb :GitBlameLine<CR>
    nnoremap <silent> <Leader>gf :GitBlameLineFloat<CR>
    nnoremap <silent> <Leader>gd :GitBlameDiff<CR>
endif

"-----------------------------------------------------------------------------
" :GitBlameLine [mode]
" 在状态栏回显当前行的 git blame 信息
"-----------------------------------------------------------------------------
command! -nargs=? -complete=customlist,gitblame#CompleteMode GitBlameLine
            \ call gitblame#show(<q-args> == '' ? g:gitblame_mode : <q-args>)

"-----------------------------------------------------------------------------
" :GitBlameLineFloat
" 以浮动窗口方式显示当前行的 git blame 信息
"-----------------------------------------------------------------------------
command! -nargs=0 GitBlameLineFloat
            \ call gitblame#show('float')

"-----------------------------------------------------------------------------
" :GitBlameLineAutoToggle
" 开启/关闭自动触发
"-----------------------------------------------------------------------------
command! -nargs=0 GitBlameLineAutoToggle
            \ let g:gitblame_auto = !g:gitblame_auto |
            \ echo 'GitBlame auto: ' . (g:gitblame_auto ? 'ON' : 'OFF')

"-----------------------------------------------------------------------------
" :GitBlameDiff
" 垂直分屏显示当前行所在提交的 diff（git show）
"-----------------------------------------------------------------------------
command! -nargs=0 GitBlameDiff
            \ call gitblame#diff()

"-----------------------------------------------------------------------------
" 自动触发：光标停留 (CursorHold / CursorHoldI) + debounce
"-----------------------------------------------------------------------------
if g:gitblame_auto
    augroup GitBlameAuto
        autocmd!
        autocmd CursorHold  * call gitblame#auto(
                    \ g:gitblame_auto_mode != '' ? g:gitblame_auto_mode : g:gitblame_mode)
        autocmd CursorHoldI * call gitblame#auto(
                    \ g:gitblame_auto_mode != '' ? g:gitblame_auto_mode : g:gitblame_mode)
    augroup END
endif
