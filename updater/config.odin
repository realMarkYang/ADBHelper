package updater

import "core:encoding/ini"

Settings :: struct {
    version, base_url: string,  //app version 以及 更新服务器地址
}

// 构建器和客户端读取同一份配置。客户端把它嵌入 EXE。
read_config :: proc() -> Settings {
    sections, err := ini.load_map_from_string(#load("../UPDATE", string), context.temp_allocator)
    if err != nil do return {}
    values := sections["update"]
    return {values["version"], values["base_url"]}
}
