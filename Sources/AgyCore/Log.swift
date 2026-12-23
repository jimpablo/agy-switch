import os

// 写进系统日志的诊断信息：出了问题（比如切换时出现两个登录页）事后能查清楚经过。
// 只记步骤、次数、耗时和错误种类；不记邮箱、授权码、登录链接、标签页标题（标题里可能有邮箱或用户在看的内容）。
// notice 级别会存盘。查看：
//   /usr/bin/log show --last 1h --predicate 'subsystem == "io.github.jimpablo.AgySwitch"'
// （zsh 里的 log 是内置命令，要写完整路径）

extension Logger {
    /// 切换账号
    static let switching = Logger(subsystem: "io.github.jimpablo.AgySwitch", category: "switch")
    /// 网页查额度：找没找到新窗口、关没关掉
    static let quota = Logger(subsystem: "io.github.jimpablo.AgySwitch", category: "quota")
}
