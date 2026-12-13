package main

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"log"
	"os"
	"regexp"
	"strings"
)

// Configuration comes from a .env file on the server for now (later: a
// secrets manager or KMS). Variables already set in the process environment
// win over the file, so systemd, Docker or a shell can still override one
// value without editing it.
//
// The file is read from $ENV_FILE if set (then it must exist), otherwise
// from ./.env if present. See .env.example for the variables.

var envKeyRe = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

// loadEnvFile applies the .env file to the process environment and returns
// the path it read ("" if there was none).
func loadEnvFile() (string, error) {
	path, explicit := os.LookupEnv("ENV_FILE")
	if !explicit || path == "" {
		path, explicit = ".env", false
	}
	f, err := os.Open(path)
	if errors.Is(err, fs.ErrNotExist) && !explicit {
		return "", nil
	}
	if err != nil {
		return "", fmt.Errorf("open env file: %w", err)
	}
	defer f.Close()

	// The file holds the master encryption key and the database password.
	if st, err := f.Stat(); err == nil && st.Mode().Perm()&0o077 != 0 {
		log.Printf("WARNING: %s is readable by other users (mode %v); run: chmod 600 %s", path, st.Mode().Perm(), path)
	}

	vars, err := parseEnv(f)
	if err != nil {
		return "", fmt.Errorf("%s: %w", path, err)
	}
	for k, v := range vars {
		if _, set := os.LookupEnv(k); set {
			continue
		}
		if err := os.Setenv(k, v); err != nil {
			return "", err
		}
	}
	return path, nil
}

// parseEnv reads KEY=VALUE lines. Supported: blank lines, # comments, an
// optional "export " prefix, 'single quoted' (literal) and "double quoted"
// values (\n, \", \\ escapes), and unquoted values with an optional
// trailing " # comment".
func parseEnv(r io.Reader) (map[string]string, error) {
	out := map[string]string{}
	sc := bufio.NewScanner(r)
	for n := 1; sc.Scan(); n++ {
		line := strings.TrimSpace(sc.Text())
		if line == "" || strings.HasPrefix(line, "#") {
			continue
		}
		line = strings.TrimPrefix(line, "export ")
		key, val, ok := strings.Cut(line, "=")
		key = strings.TrimSpace(key)
		if !ok || !envKeyRe.MatchString(key) {
			return nil, fmt.Errorf("line %d: expected KEY=VALUE", n)
		}
		v, err := parseEnvValue(strings.TrimSpace(val))
		if err != nil {
			return nil, fmt.Errorf("line %d (%s): %w", n, key, err)
		}
		out[key] = v
	}
	return out, sc.Err()
}

func parseEnvValue(v string) (string, error) {
	switch {
	case strings.HasPrefix(v, "'"):
		end := strings.Index(v[1:], "'")
		if end < 0 {
			return "", errors.New("unterminated single quote")
		}
		return v[1 : 1+end], checkTrailing(v[2+end:])
	case strings.HasPrefix(v, `"`):
		var b strings.Builder
		for i := 1; i < len(v); i++ {
			switch c := v[i]; {
			case c == '"':
				return b.String(), checkTrailing(v[i+1:])
			case c == '\\' && i+1 < len(v):
				i++
				switch v[i] {
				case 'n':
					b.WriteByte('\n')
				case 't':
					b.WriteByte('\t')
				default: // \" \\ and anything else: the character itself
					b.WriteByte(v[i])
				}
			default:
				b.WriteByte(c)
			}
		}
		return "", errors.New("unterminated double quote")
	default:
		if i := strings.Index(v, " #"); i >= 0 {
			v = v[:i]
		}
		return strings.TrimSpace(v), nil
	}
}

// checkTrailing allows only whitespace or a comment after a quoted value.
func checkTrailing(rest string) error {
	rest = strings.TrimSpace(rest)
	if rest == "" || strings.HasPrefix(rest, "#") {
		return nil
	}
	return errors.New("unexpected text after closing quote")
}
