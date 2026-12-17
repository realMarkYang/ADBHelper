package updater

import "core:crypto/sha2"
import "core:encoding/hex"
import "core:strconv"
import "core:strings"
import "core:time"

@(private)
MAX_EXE_SIZE :: 64 * 1024 * 1024

@(private)
Url :: struct
{
	host: string,
	path: string,
	port: u16,
	tls:  bool,
}

// The manifest and executable are always fetched from the configured server.
@(private)
parse_url :: proc(base, filename: string) -> (url: Url, ok: bool)
{
	rest: string
	if strings.has_prefix(base, "https://")
	{
		rest = base[len("https://"):]
		url.tls = true
		url.port = 443
	}
	else if strings.has_prefix(base, "http://")
	{
		rest = base[len("http://"):]
		url.port = 80
	}
	else
	{
		return
	}

	authority, _, path := strings.partition(rest, "/")
	host, colon, port_text := strings.partition(authority, ":")
	if host == ""
	{
        return
    }
	for c in host
	{
		if !((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '.' || c == '-')
		{
			return
		}
	}
	if strings.contains_any(path, "?#\\")
	{
        return
    }

	if colon != ""
	{
		number, valid := strconv.parse_u64(port_text, 10)
		if !valid || number == 0 || number > 65535
		{
            return
        }
		url.port = u16(number)
	}

	url.host = host
	path = strings.trim_right(path, "/")
	if path == ""
	{
		url.path = strings.concatenate({"/", filename}, context.temp_allocator)
	}
	else
	{
		url.path = strings.concatenate({"/", path, "/", filename}, context.temp_allocator)
	}
	return url, true
}

@(private)
download :: proc(base_url, filename: string, limit: int) -> (data: []byte, ok: bool)
{
	url, valid := parse_url(base_url, filename)
	if !valid
	{
        return
    }

	// HTTPS uses the system proxy and certificate validation; HTTP is direct.
	access: u32 = WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY if url.tls else WINHTTP_ACCESS_TYPE_NO_PROXY
	session := WinHttpOpen(wide("ADBHelper"), access, nil, nil, 0)
	if session == nil
	{
        return
    }
	defer WinHttpCloseHandle(session)

	if !WinHttpSetTimeouts(session, 4000, 4000, 4000, 8000)
	{
        return
    }

	connection := WinHttpConnect(session, wide(url.host), url.port, 0)
	if connection == nil
	{
        return
    }
	defer WinHttpCloseHandle(connection)

	flags: u32 = WINHTTP_FLAG_SECURE if url.tls else 0
	request := WinHttpOpenRequest(connection, wide("GET"), wide(url.path), nil, nil, nil, flags)
	if request == nil
	{
        return
    }
	defer WinHttpCloseHandle(request)

	// Do not let the server redirect to another download address.
	redirect_policy: u32 = WINHTTP_OPTION_REDIRECT_POLICY_NEVER
	if !WinHttpSetOption(request, WINHTTP_OPTION_REDIRECT_POLICY, &redirect_policy, size_of(redirect_policy))
	{
        return
    }
	if !WinHttpSendRequest(request, nil, 0, nil, 0, 0, 0)
	{
        return
    }
	if !WinHttpReceiveResponse(request, nil)
	{
        return
    }

	status: u32
	size := u32(size_of(status))
	query: u32 = WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER
	if !WinHttpQueryHeaders(request, query, nil, &status, &size, nil)
	{
        return
    }
	if status != 200
	{
        return
    }

	bytes := make([dynamic]byte, context.temp_allocator)
	buffer: [64 * 1024]byte
	started := time.tick_now()
	for
	{
		count: u32
		if !WinHttpReadData(request, &buffer, len(buffer), &count)
		{
            return
        }
		if count == 0
		{
            return bytes[:], true
        }
		if len(bytes) + int(count) > limit
		{
            return
        }
		if time.tick_since(started) > 120 * time.Second
		{
            return
        }
		append(&bytes, ..buffer[:count])
	}
}

@(private)
download_executable :: proc(base_url, hash: string) -> []byte
{
	expected, err := hex.decode(transmute([]byte)hash, context.temp_allocator)
	if err != nil || len(expected) != 32
	{
        return nil
    }

	bytes, ok := download(base_url, "ADBHelper.exe", MAX_EXE_SIZE)
	if !ok || len(bytes) < 2 || bytes[0] != 'M' || bytes[1] != 'Z'
	{
		return nil
	}

	if !matches_sha256(bytes, expected)
	{
        return nil
    }
	return bytes
}

@(private)
matches_sha256 :: proc(data, expected: []byte) -> bool
{
	if len(expected) != 32
	{
        return false
    }
	hash: sha2.Context_256
	digest: [32]byte
	sha2.init_256(&hash)
	sha2.update(&hash, data)
	sha2.final(&hash, digest[:])
	for byte_value, i in digest
	{
		if byte_value != expected[i]
		{
            return false
        }
	}
	return true
}
