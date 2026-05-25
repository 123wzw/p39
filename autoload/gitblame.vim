"=============================================================================
" autoload/gitblame.vim
" GitBlameLine - 异步显示当前行的 Git blame 信息
"   - 使用 job_start / jobstart 异步调用 git，不阻塞 UI
"   - 光标停留 debounce：仅在光标停止移动 300ms 后才查询
"=============================================================================

let s:default_mode = 'statusline'

"-----------------------------------------------------------------------------
" 状态与缓存
"-----------------------------------------------------------------------------
let s:cache      = {'buf': '', 'line': -1, 'info': {}, 'time': 0}
let s:debounce_timer = -1
let s:current_job  = {'id': -1, 'buf': '', 'line': -1, 'mode': ''}
let s:win_refs     = {}

"-----------------------------------------------------------------------------
" s:is_neovim()
"-----------------------------------------------------------------------------
function! s:is_neovim() abort
    return has('nvim')
endfunction

"-----------------------------------------------------------------------------
" s:job_start(cmd, opts) - 统一 Vim/Neovim 异步接口
"   返回 job id
"-----------------------------------------------------------------------------
function! s:job_start(cmd, opts) abort
    if s:is_neovim()
        return jobstart(a:cmd, a:opts)
    else
        return job_start(a:cmd, a:opts)
    endif
endfunction

function! s:job_stop(jobid) abort
    if a:jobid <= 0
        return
    endif
    if s:is_neovim()
        call jobstop(a:jobid)
    else
        call job_stop(a:jobid)
    endif
endfunction

"-----------------------------------------------------------------------------
" s:parse_porcelain(out, line_no)
" 解析 git blame --porcelain 输出为字典
"-----------------------------------------------------------------------------
function! s:parse_porcelain(out, line_no) abort
    let l:info = {
        \ 'hash':        '',
        \ 'author':      '',
        \ 'author_mail': '',
        \ 'date':        '',
        \ 'summary':     '',
        \ 'line':        getline(a:line_no)
        \ }

    if empty(a:out)
        return l:info
    endif

    let l:lines = split(a:out, "\n")
    let l:hash_set = 0
    for l:ln in l:lines
        if l:ln =~# '^[0-9a-f]\{40\}'
            if !l:hash_set
                let l:info.hash = matchstr(l:ln, '^[0-9a-f]\{40\}')
                let l:hash_set = 1
            endif
        elseif l:ln =~# '^author '
            let l:info.author = substitute(l:ln, '^author ', '', '')
        elseif l:ln =~# '^author-mail '
            let l:info.author_mail = substitute(substitute(l:ln, '^author-mail ', '', ''), '^<\|>$', '', 'g')
        elseif l:ln =~# '^author-time '
            let l:ts = substitute(l:ln, '^author-time ', '', '') + 0
            if l:ts > 0
                let l:info.date = strftime('%Y-%m-%d %H:%M:%S', l:ts)
            endif
        elseif l:ln =~# '^summary '
            let l:info.summary = substitute(l:ln, '^summary ', '', '')
        endif
    endfor
    return l:info
endfunction

"-----------------------------------------------------------------------------
" s:on_stdout(jobid, data, event) - Neovim 回调
" s:on_callback(job)             - Vim 8 回调
" 统一在 s:job 中累积输出
"-----------------------------------------------------------------------------
function! s:on_stdout(jobid, data, event) abort
    if !has_key(s:win_refs, string(a:jobid))
        return
    endif
    let s:win_refs[string(a:jobid)].out .= join(a:data, "\n")
endfunction

function! s:on_stderr(jobid, data, event) abort
endfunction

"-----------------------------------------------------------------------------
" s:on_exit(jobid, exit_val, event) - Neovim 退出回调
"-----------------------------------------------------------------------------
function! s:on_exit(jobid, exit_val, event) abort
    let l:key = string(a:jobid)
    if !has_key(s:win_refs, l:key)
        return
    endif
    let l:ctx = s:win_refs[l:key]
    call remove(s:win_refs, l:key)

    " 如果光标已移到别的行/文件，丢弃结果
    if l:ctx.buf != expand('%:p') || l:ctx.line != line('.')
        return
    endif

    let l:info = s:parse_porcelain(l:ctx.out, l:ctx.line)

    " 写入缓存
    let s:cache = {'buf': l:ctx.buf, 'line': l:ctx.line, 'info': l:info, 'time': localtime()}

    " 根据 mode 显示
    if l:ctx.mode ==# 'float'
        call s:show_float(l:info)
    else
        call s:show_statusline(l:info)
    endif
endfunction

"-----------------------------------------------------------------------------
" s:on_vim_callback(job) - Vim 8 回调
"-----------------------------------------------------------------------------
function! s:on_vim_callback(job) abort
    let l:key = get(s:win_refs, '_vim_' . a:job, '')
    if empty(l:key)
        return
    endif
    let l:ctx = l:key
    call remove(s:win_refs, '_vim_' . a:job)

    if l:ctx.buf != expand('%:p') || l:ctx.line != line('.')
        return
    endif

    let l:out = join(job_read(a:job), "\n")
    let l:info = s:parse_porcelain(l:out, l:ctx.line)
    let s:cache = {'buf': l:ctx.buf, 'line': l:ctx.line, 'info': l:info, 'time': localtime()}

    if l:ctx.mode ==# 'float'
        call s:show_float(l:info)
    else
        call s:show_statusline(l:info)
    endif
endfunction

"-----------------------------------------------------------------------------
" s:show_statusline(info)
"-----------------------------------------------------------------------------
function! s:show_statusline(info) abort
    if empty(get(a:info, 'hash', ''))
        echohl WarningMsg
        echo 'GitBlame: 未获取到提交信息（该文件可能未被跟踪）'
        echohl None
        return
    endif
    let l:msg = gitblame#format(a:info)
    echohl Directory
    echo l:msg
    echohl None
endfunction

"-----------------------------------------------------------------------------
" s:show_float(info)
"-----------------------------------------------------------------------------
function! s:show_float(info) abort
    if !exists('*nvim_create_buf') || !exists('*nvim_open_win')
        call s:show_statusline(a:info)
        return
    endif

    if empty(get(a:info, 'hash', ''))
        echohl WarningMsg
        echo 'GitBlame: 未获取到提交信息（该文件可能未被跟踪）'
        echohl None
        return
    endif

    let l:hash     = get(a:info, 'hash', '')
    let l:author   = get(a:info, 'author', '')
    let l:mail     = get(a:info, 'author_mail', '')
    let l:date     = get(a:info, 'date', '')
    let l:summary  = get(a:info, 'summary', '')
    let l:src_line = get(a:info, 'line', '')

    let l:lines = [
        \ 'Hash:    ' . l:hash,
        \ 'Author:  ' . printf('%s <%s>', l:author, l:mail),
        \ 'Date:    ' . l:date,
        \ 'Summary: ' . l:summary,
        \ 'Line:    ' . printf('L%d: %s', line('.'), l:src_line),
        \ ]

    let l:width = 0
    for l:ln in l:lines
        let l:width = max([l:width, strwidth(l:ln)])
    endfor
    let l:width = min([l:width + 4, &columns - 2])

    let l:buf = nvim_create_buf(v:false, v:true)
    call nvim_buf_set_lines(l:buf, 0, -1, v:true, l:lines)

    let l:opts = {
        \ 'relative': 'editor',
        \ 'row':      (&lines - len(l:lines) - 4),
        \ 'col':      (&columns - l:width) / 2,
        \ 'width':    l:width,
        \ 'height':   len(l:lines),
        \ 'style':    'minimal',
        \ 'border':   'rounded',
        \ 'title':    ' GitBlame ',
        \ }

    let l:win = nvim_open_win(l:buf, v:false, l:opts)
    call setwinvar(l:win, '&winhl', 'Normal:NormalFloat,FloatBorder:FloatBorder')

    call timer_start(3000, { -> s:close_win(l:win, l:buf) })
endfunction

function! s:close_win(win, buf) abort
    if win_id2win(a:win) > 0
        call nvim_win_close(a:win, v:true)
    endif
    if nvim_buf_is_loaded(a:buf)
        call nvim_buf_delete(a:buf, {'force': v:true})
    endif
endfunction

"-----------------------------------------------------------------------------
" s:start_blame_job(mode, force)
" 启动异步 git blame 任务
"   mode  : 'statusline' | 'float'
"   force : 1 = 忽略缓存直接查询
"-----------------------------------------------------------------------------
function! s:start_blame_job(mode, force) abort
    let l:bufname = expand('%:p')
    let l:line = line('.')

    if empty(l:bufname) || !filereadable(l:bufname)
        return
    endif

    " 缓存命中：5 秒内同一行已查询过
    if !a:force
        \ && s:cache.buf == l:bufname
        \ && s:cache.line == l:line
        \ && localtime() - s:cache.time < 5
        call (a:mode ==# 'float' ? function('s:show_float') : function('s:show_statusline'))(s:cache.info)
        return
    endif

    " 停掉上一个未完成的 job，避免结果错乱
    if s:current_job.id > 0
        call s:job_stop(s:current_job.id)
        let l:old_key = string(s:current_job.id)
        if has_key(s:win_refs, l:old_key)
            call remove(s:win_refs, l:old_key)
        endif
        let s:current_job.id = -1
    endif

    let l:null = (has('win32') || has('win64')) ? 'nul' : '/dev/null'
    let l:cmd = printf('git blame -L %d,%d --porcelain -- "%s" 2>%s',
                \ l:line, l:line, l:bufname, l:null)

    if s:is_neovim()
        let l:jobid = jobstart(l:cmd, {
            \ 'on_stdout': function('s:on_stdout'),
            \ 'on_stderr': function('s:on_stderr'),
            \ 'on_exit':   function('s:on_exit'),
            \ 'stdout_buffered': v:true,
            \ })
        if l:jobid > 0
            let s:win_refs[string(l:jobid)] = {
                \ 'out':  '',
                \ 'buf':  l:bufname,
                \ 'line': l:line,
                \ 'mode': a:mode,
                \ }
            let s:current_job = {'id': l:jobid, 'buf': l:bufname, 'line': l:line, 'mode': a:mode}
        endif
    else
        let l:opts = {
            \ 'callback': function('s:on_vim_callback'),
            \ 'out_io': 'buffer',
            \ 'err_io': 'null',
            \ }
        let l:job = job_start(l:cmd, l:opts)
        if l:job > 0
            let s:win_refs['_vim_' . l:job] = {
                \ 'buf':  l:bufname,
                \ 'line': l:line,
                \ 'mode': a:mode,
                \ }
            let s:current_job = {'id': l:job, 'buf': l:bufname, 'line': l:line, 'mode': a:mode}
        endif
    endif
endfunction

"-----------------------------------------------------------------------------
" s:debounce(mode, delay_ms)
" 光标停留延迟：delay_ms 毫秒后若光标未移动，才真正触发查询
" force=0 走缓存
"-----------------------------------------------------------------------------
function! s:debounce(mode, delay_ms, force) abort
    " 取消上一个 debounce 计时器
    if s:debounce_timer != -1
        call timer_stop(s:debounce_timer)
        let s:debounce_timer = -1
    endif

    let l:mode    = a:mode
    let l:bufname = expand('%:p')
    let l:line    = line('.')
    let l:force   = a:force

    let s:debounce_timer = timer_start(a:delay_ms,
                \ { -> s:debounce_fire(l:mode, l:bufname, l:line, l:force) })
endfunction

function! s:debounce_fire(mode, bufname, line, force) abort
    let s:debounce_timer = -1
    " 检查光标是否还在原位
    if a:bufname != expand('%:p') || a:line != line('.')
        return
    endif
    call s:start_blame_job(a:mode, a:force)
endfunction

"-----------------------------------------------------------------------------
" gitblame#current_line_info(...)
" 同步接口（向后兼容），优先使用缓存；缓存未命中则返回 {}
"-----------------------------------------------------------------------------
function! gitblame#current_line_info(...) abort
    let l:use_cache = get(a:000, 0, 0)
    let l:bufname = expand('%:p')
    let l:line = line('.')

    if l:use_cache
        \ && s:cache.buf == l:bufname
        \ && s:cache.line == l:line
        \ && localtime() - s:cache.time < 5
        return s:cache.info
    endif

    " 同步模式下也走缓存，不阻塞 —— 返回缓存或空
    return s:cache.info
endfunction

"-----------------------------------------------------------------------------
" gitblame#format(info)
"-----------------------------------------------------------------------------
function! gitblame#format(info) abort
    if empty(a:info) || empty(get(a:info, 'hash', ''))
        return 'GitBlame: 未获取到提交信息（该文件可能未被跟踪）'
    endif
    let l:hash_short = strpart(get(a:info, 'hash', ''), 0, 7)
    let l:author     = get(a:info, 'author', '')
    let l:mail       = get(a:info, 'author_mail', '')
    let l:date       = get(a:info, 'date', '')
    let l:summary    = get(a:info, 'summary', '')

    let l:author_part = l:author
    if !empty(l:mail)
        let l:author_part = printf('%s <%s>', l:author, l:mail)
    endif

    let l:line_no = line('.')
    return printf('L%d %s | %s | %s | %s',
                \ l:line_no, l:hash_short, l:author_part, l:date, l:summary)
endfunction

"-----------------------------------------------------------------------------
" gitblame#statusline()
" 手动触发：状态栏回显
"-----------------------------------------------------------------------------
function! gitblame#statusline() abort
    call s:start_blame_job('statusline', 1)
endfunction

"-----------------------------------------------------------------------------
" gitblame#floatwin()
" 手动触发：浮动窗口
"-----------------------------------------------------------------------------
function! gitblame#floatwin() abort
    call s:start_blame_job('float', 1)
endfunction

"-----------------------------------------------------------------------------
" gitblame#show(mode)
"-----------------------------------------------------------------------------
function! gitblame#show(mode) abort
    if a:mode ==# 'float'
        call gitblame#floatwin()
    else
        call gitblame#statusline()
    endif
endfunction

"-----------------------------------------------------------------------------
" gitblame#auto(mode)
" 自动触发入口（由 CursorHold / CursorHoldI 调用，走 debounce + 缓存）
"-----------------------------------------------------------------------------
function! gitblame#auto(mode) abort
    let l:delay = get(g:, 'gitblame_debounce_ms', 300)
    call s:debounce(a:mode, l:delay, 0)
endfunction

"-----------------------------------------------------------------------------
" gitblame#CompleteMode
"-----------------------------------------------------------------------------
function! gitblame#CompleteMode(ArgLead, CmdLine, CursorPos) abort
    return filter(['statusline', 'float'], 'v:val =~ "^" . a:ArgLead')
endfunction

"-----------------------------------------------------------------------------
" gitblame#statusline_expr()
" 嵌入 statusline 的表达式 —— 直接读缓存，零开销
"-----------------------------------------------------------------------------
function! gitblame#statusline_expr() abort
    if empty(s:cache.info) || empty(get(s:cache.info, 'hash', ''))
        return ''
    endif
    let l:hash_short = strpart(get(s:cache.info, 'hash', ''), 0, 7)
    let l:author     = get(s:cache.info, 'author', '')
    let l:summary    = get(s:cache.info, 'summary', '')
    return printf('%s %s: %s', l:hash_short, l:author, l:summary)
endfunction

"=============================================================================
" Diff 功能
"=============================================================================

let s:diff_job = {'id': -1, 'hash': '', 'bufname': ''}
let s:diff_win = {'win': -1, 'buf': -1}

"-----------------------------------------------------------------------------
" gitblame#diff()
" :GitBlameDiff 入口 —— 打开垂直分屏显示当前行所在提交的 diff
"-----------------------------------------------------------------------------
function! gitblame#diff() abort
    " 优先使用缓存中的 hash
    let l:bufname = expand('%:p')
    let l:line = line('.')
    let l:hash = ''

    if s:cache.buf == l:bufname && s:cache.line == l:line && !empty(get(s:cache.info, 'hash', ''))
        let l:hash = s:cache.info.hash
    else
        " 缓存未命中，先异步查询 blame，再在回调中触发 diff
        call s:start_blame_for_diff(l:bufname, l:line)
        return
    endif

    call s:start_diff_job(l:hash, l:bufname)
endfunction

"-----------------------------------------------------------------------------
" s:start_blame_for_diff(bufname, line)
" 为获取 hash 而临时做一次异步 blame
"-----------------------------------------------------------------------------
function! s:start_blame_for_diff(bufname, line) abort
    let l:null = (has('win32') || has('win64')) ? 'nul' : '/dev/null'
    let l:cmd = printf('git blame -L %d,%d --porcelain -- "%s" 2>%s',
                \ a:line, a:line, a:bufname, l:null)

    if s:is_neovim()
        let l:ctx = {'out': '', 'buf': a:bufname, 'line': a:line, 'mode': 'diff'}
        let l:jobid = jobstart(l:cmd, {
            \ 'on_stdout': function('s:on_diff_blame_stdout'),
            \ 'on_stderr': function('s:on_stderr'),
            \ 'on_exit':   function('s:on_diff_blame_exit'),
            \ 'stdout_buffered': v:true,
            \ })
        if l:jobid > 0
            let s:win_refs['_diff_blame_' . l:jobid] = l:ctx
        endif
    else
        let l:job = job_start(l:cmd, {
            \ 'callback': function('s:on_diff_blame_vim_callback'),
            \ 'out_io': 'buffer',
            \ 'err_io': 'null',
            \ })
        if l:job > 0
            let s:win_refs['_diff_blame_vim_' . l:job] = {
                \ 'buf': a:bufname, 'line': a:line, 'mode': 'diff'
                \ }
        endif
    endif
endfunction

function! s:on_diff_blame_stdout(jobid, data, event) abort
    let l:key = '_diff_blame_' . a:jobid
    if has_key(s:win_refs, l:key)
        let s:win_refs[l:key].out .= join(a:data, "\n")
    endif
endfunction

function! s:on_diff_blame_exit(jobid, exit_val, event) abort
    let l:key = '_diff_blame_' . a:jobid
    if !has_key(s:win_refs, l:key)
        return
    endif
    let l:ctx = s:win_refs[l:key]
    call remove(s:win_refs, l:key)

    if l:ctx.buf != expand('%:p') || l:ctx.line != line('.')
        return
    endif

    let l:info = s:parse_porcelain(l:ctx.out, l:ctx.line)
    if empty(get(l:info, 'hash', ''))
        echohl WarningMsg
        echo 'GitBlameDiff: 未获取到提交信息'
        echohl None
        return
    endif

    " 更新缓存
    let s:cache = {'buf': l:ctx.buf, 'line': l:ctx.line, 'info': l:info, 'time': localtime()}
    call s:start_diff_job(l:info.hash, l:ctx.buf)
endfunction

function! s:on_diff_blame_vim_callback(job) abort
    let l:key = '_diff_blame_vim_' . a:job
    if !has_key(s:win_refs, l:key)
        return
    endif
    let l:ctx = s:win_refs[l:key]
    call remove(s:win_refs, l:key)

    if l:ctx.buf != expand('%:p') || l:ctx.line != line('.')
        return
    endif

    let l:out = join(job_read(a:job), "\n")
    let l:info = s:parse_porcelain(l:out, l:ctx.line)
    if empty(get(l:info, 'hash', ''))
        echohl WarningMsg
        echo 'GitBlameDiff: 未获取到提交信息'
        echohl None
        return
    endif

    let s:cache = {'buf': l:ctx.buf, 'line': l:ctx.line, 'info': l:info, 'time': localtime()}
    call s:start_diff_job(l:info.hash, l:ctx.buf)
endfunction

"-----------------------------------------------------------------------------
" s:start_diff_job(hash, bufname)
" 启动异步 git show 来获取 diff
"-----------------------------------------------------------------------------
function! s:start_diff_job(hash, bufname) abort
    " 停掉上一个 diff job
    if s:diff_job.id > 0
        call s:job_stop(s:diff_job.id)
        let s:diff_job.id = -1
    endif

    let l:null = (has('win32') || has('win64')) ? 'nul' : '/dev/null'
    let l:cmd = printf('git show --format=fuller --patch --no-color %s 2>%s',
                \ a:hash, l:null)

    if s:is_neovim()
        let l:jobid = jobstart(l:cmd, {
            \ 'on_stdout': function('s:on_diff_stdout'),
            \ 'on_stderr': function('s:on_stderr'),
            \ 'on_exit':   function('s:on_diff_exit'),
            \ 'stdout_buffered': v:true,
            \ })
        if l:jobid > 0
            let s:win_refs['_diff_' . l:jobid] = {
                \ 'out':  '',
                \ 'hash': a:hash,
                \ 'buf':  a:bufname,
                \ }
            let s:diff_job = {'id': l:jobid, 'hash': a:hash, 'bufname': a:bufname}
        endif
    else
        let l:job = job_start(l:cmd, {
            \ 'callback': function('s:on_diff_vim_callback'),
            \ 'out_io': 'buffer',
            \ 'err_io': 'null',
            \ })
        if l:job > 0
            let s:win_refs['_diff_vim_' . l:job] = {
                \ 'hash': a:hash,
                \ 'buf':  a:bufname,
                \ }
            let s:diff_job = {'id': l:job, 'hash': a:hash, 'bufname': a:bufname}
        endif
    endif

    echohl Directory
    echo 'GitBlameDiff: 正在获取 ' . strpart(a:hash, 0, 7) . ' 的 diff ...'
    echohl None
endfunction

"-----------------------------------------------------------------------------
" s:on_diff_stdout / s:on_diff_exit (Neovim)
"-----------------------------------------------------------------------------
function! s:on_diff_stdout(jobid, data, event) abort
    let l:key = '_diff_' . a:jobid
    if has_key(s:win_refs, l:key)
        let s:win_refs[l:key].out .= join(a:data, "\n")
    endif
endfunction

function! s:on_diff_exit(jobid, exit_val, event) abort
    let l:key = '_diff_' . a:jobid
    if !has_key(s:win_refs, l:key)
        return
    endif
    let l:ctx = s:win_refs[l:key]
    call remove(s:win_refs, l:key)
    let s:diff_job.id = -1

    if empty(l:ctx.out)
        echohl WarningMsg
        echo 'GitBlameDiff: 未获取到 diff 内容'
        echohl None
        return
    endif

    call s:show_diff_window(l:ctx.out, l:ctx.hash)
endfunction

"-----------------------------------------------------------------------------
" s:on_diff_vim_callback (Vim 8)
"-----------------------------------------------------------------------------
function! s:on_diff_vim_callback(job) abort
    let l:key = '_diff_vim_' . a:job
    if !has_key(s:win_refs, l:key)
        return
    endif
    let l:ctx = s:win_refs[l:key]
    call remove(s:win_refs, l:key)
    let s:diff_job.id = -1

    let l:out = join(job_read(a:job), "\n")
    if empty(l:out)
        echohl WarningMsg
        echo 'GitBlameDiff: 未获取到 diff 内容'
        echohl None
        return
    endif

    call s:show_diff_window(l:out, l:ctx.hash)
endfunction

"-----------------------------------------------------------------------------
" s:show_diff_window(content, hash)
" 垂直分屏显示 diff 内容
"-----------------------------------------------------------------------------
function! s:show_diff_window(content, hash) abort
    let l:lines = split(a:content, "\n")
    if empty(l:lines)
        return
    endif

    " 如果已存在 diff 窗口，先关闭
    if s:diff_win.win != -1 && win_id2win(s:diff_win.win) > 0
        call nvim_win_close(s:diff_win.win, v:true)
    endif

    " 创建新 buffer
    let l:buf = nvim_create_buf(v:false, v:true)
    call nvim_buf_set_lines(l:buf, 0, -1, v:true, l:lines)

    " 设置 buffer 属性
    call setbufvar(l:buf, '&filetype', 'diff')
    call setbufvar(l:buf, '&buftype', 'nofile')
    call setbufvar(l:buf, '&bufhidden', 'wipe')
    call setbufvar(l:buf, '&swapfile', 0)
    call setbufvar(l:buf, '&modifiable', 0)

    " 垂直分屏打开
    let l:win_width = float2nr(&columns * 0.5)
    execute 'vertical rightbelow ' . l:win_width . 'new'
    let l:win = winnr('$')

    " 切换到新窗口并设置 buffer
    execute l:win . 'wincmd w'
    call nvim_win_set_buf(0, l:buf)

    " 设置窗口标题
    let l:title = ' GitBlameDiff: ' . strpart(a:hash, 0, 7) . ' '
    call setwinvar(0, '&winhl', 'Normal:NormalFloat')

    " 在 diff buffer 中定位到第一处差异
    call search('^@@', 'w')

    " 自动命令：关闭窗口时清理
    autocmd BufWipeout <buffer> let s:diff_win = {'win': -1, 'buf': -1}

    let s:diff_win = {'win': win_getid(), 'buf': l:buf}

    echohl Directory
    echo 'GitBlameDiff: 显示提交 ' . strpart(a:hash, 0, 7) . ' 的 diff'
    echohl None
endfunction
