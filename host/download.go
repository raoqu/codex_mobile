package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"fmt"
	"html"
	"image"
	_ "image/gif"
	"image/jpeg"
	"io"
	"mime"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"syscall"
	"time"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/ast"
	"github.com/yuin/goldmark/text"
	"github.com/yuin/goldmark/util"
	"golang.org/x/image/draw"
	_ "golang.org/x/image/webp"
)

const downloadLimit = 128 << 20

func generatedImage(path string) string {
	return "![生成图片](" + (&url.URL{Path: path}).String() + ")"
}

// A reference selects a destination already present in this turn. It is not
// an access token. Resolve it from the current message, never a supplied path.
func fileHash(path string) string {
	return fmt.Sprintf("%x", sha256.Sum256([]byte(path)))
}

type nativeLookup struct {
	ref, path, encoded, name string
}

// Only keep the selected payload during a download, not when building a page.
func (l *nativeLookup) image(path, src string) (Attachment, bool) {
	name := filepath.Base(path)
	var encoded string
	if path == "" {
		header, body, ok := strings.Cut(src, ",")
		if !ok || !strings.HasPrefix(header, "data:image/") || !strings.HasSuffix(header, ";base64") || len(body) > base64.StdEncoding.EncodedLen(fileLimit) {
			return Attachment{}, false
		}
		ext := strings.TrimSuffix(strings.TrimPrefix(header, "data:image/"), ";base64")
		if !slices.Contains([]string{"png", "jpeg", "jpg", "gif", "webp", "heic", "avif"}, ext) {
			return Attachment{}, false
		}
		name, encoded = "图片."+ext, body
	}
	if !safeName(name) {
		return Attachment{}, false
	}
	ref := "native-" + fileHash(path+encoded)
	if l != nil && l.ref == ref {
		l.name, l.path, l.encoded = name, path, encoded
	}
	return Attachment{Ref: ref, Name: name, Image: true}, true
}

var markdown = goldmark.New()

// Some desktop answers omit angle brackets around file names containing spaces.
// Apply the same narrow repair as Prose before parsing Markdown.
var spacedFile = regexp.MustCompile(`\]\(([^()<>"'\r\n ]+ [^()<>"'\r\n]*\.[a-zA-Z0-9]+)\)`)
var lineSuffix = regexp.MustCompile(`:[0-9]+(:[0-9]+)?$`)

func linkedPath(message, ref string) string {
	hasCitation := strings.Contains(message, ":codex-file-citation{")
	if !strings.Contains(message, "[") && !hasCitation {
		return ""
	}
	message = spacedFile.ReplaceAllString(message, "](<$1>)")
	tree := markdown.Parser().Parse(text.NewReader([]byte(message)))
	var path string
	_ = ast.Walk(tree, func(node ast.Node, entering bool) (ast.WalkStatus, error) {
		if !entering {
			return ast.WalkContinue, nil
		}
		var dest []byte
		switch n := node.(type) {
		case *ast.CodeSpan:
			return ast.WalkSkipChildren, nil
		case *ast.Text:
			if hasCitation {
				for parent := n.Parent(); parent != nil; parent = parent.Parent() {
					switch parent.(type) {
					case *ast.Link, *ast.Image:
						return ast.WalkContinue, nil
					}
				}
				path = citationPath(message, n.Segment.Start, n.Segment.Stop, ref)
				if path != "" {
					return ast.WalkStop, nil
				}
			}
			return ast.WalkContinue, nil
		case *ast.Link:
			dest = n.Destination
		case *ast.Image:
			dest = n.Destination
		default:
			return ast.WalkContinue, nil
		}
		// Foundation trims padding inside <...> before decoding entities and
		// percent escapes. Keep encoded and internal spaces in the file name.
		dest = bytes.Trim(dest, " \t")
		u, err := url.Parse(html.UnescapeString(string(util.UnescapePunctuations(dest))))
		if err != nil || u.Path == "" || u.User != nil || (u.Host != "" && !(u.Scheme == "file" && u.Host == "localhost")) ||
			(u.Scheme != "" && u.Scheme != "file" && u.Scheme != "sandbox") {
			return ast.WalkContinue, nil
		}
		// Foundation can re-escape an existing %20 in a non-ASCII URL.
		if fileHash(u.Path) == ref || (u.RawPath != "" && fileHash(u.RawPath) == ref) {
			path = lineSuffix.ReplaceAllString(u.Path, "")
			return ast.WalkStop, nil
		}
		return ast.WalkContinue, nil
	})
	return path
}

type fileSource struct {
	path, name, encoded, digest string
	size                        int64
}

func (s *Store) resolveFile(ctx context.Context, chatID, jobID, ref string) (fileSource, string) {
	s.Lock()
	c := s.chat(chatID)
	if c == nil || c.Hidden || c.Archived {
		s.Unlock()
		return fileSource{}, ""
	}
	p := s.project(c.Project)
	if p == nil || p.Hidden {
		s.Unlock()
		return fileSource{}, ""
	}
	project, thread, desktop := p.Path, c.Thread, c.Desktop
	var job Job
	for _, j := range s.Jobs {
		if j.Chat == chatID && j.ID == jobID && j.Status != "steered" {
			job = *j
			job.Items = slices.Clone(j.Items)
			break
		}
	}
	s.Unlock()

	// Re-read just this turn outside the scheduler lock, including after a
	// page eviction or restart. Do not trust a client-supplied thread ID.
	native := strings.HasPrefix(jobID, "desktop-")
	if !native && job.ID == "" {
		return fileSource{}, ""
	}
	if native {
		job.Turn = strings.TrimPrefix(jobID, "desktop-")
	}
	if native || strings.HasPrefix(ref, "native-") {
		if !desktop || s.desktop == nil || job.Turn == "" {
			return fileSource{}, ""
		}
		lookup := &nativeLookup{ref: ref}
		job = Job{Turn: job.Turn}
		tx, err := s.desktop.history.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
		if err != nil {
			return fileSource{}, ""
		}
		defer tx.Rollback()
		if fillTurn(ctx, tx, thread, &job, lookup) != nil {
			return fileSource{}, ""
		}
		if lookup.name != "" {
			return fileSource{path: lookup.path, encoded: lookup.encoded, name: lookup.name}, project
		}
		if !native {
			return fileSource{}, ""
		}
	}

	if strings.HasPrefix(ref, visualizationPrefix) {
		path := visualizationPath(job.Summary, ref)
		for _, it := range job.Items {
			if path != "" {
				break
			}
			if it.Kind == "message" {
				path = visualizationPath(it.Text, ref)
			}
		}
		if path == "" || !safeName(filepath.Base(path)) {
			return fileSource{}, ""
		}
		return fileSource{path: path, name: filepath.Base(path)}, project
	}

	var path string
	if len(ref) == sha256.Size*2 {
		path = linkedPath(job.Summary, ref)
		for _, it := range job.Items {
			if path != "" {
				break
			}
			if it.Kind == "message" || it.Kind == "image" {
				path = linkedPath(it.Text, ref)
			}
		}
	}

	// A reply may link back to an input file. Require the same attachment
	// membership and integrity checks as a tap on the original message.
	root := s.attachmentRoot()
	upload := func(files []Attachment) fileSource {
		for i, a := range files {
			if len(a.Batch) != 32 || !safeName(a.Name) || a.Digest == "" {
				continue
			}
			rel := filepath.Join(a.Batch, strconv.Itoa(i), a.Name)
			if ref == a.Batch+"-"+strconv.Itoa(i) || path == filepath.Join(root, rel) {
				return fileSource{path: rel, name: a.Name, digest: a.Digest, size: a.Size}
			}
		}
		return fileSource{}
	}
	if f := upload(job.Attachments); f.name != "" {
		return f, root
	}
	for _, it := range job.Items {
		if it.Kind == "steer" {
			if f := upload(it.Attachments); f.name != "" {
				return f, root
			}
		}
	}
	if path == "" || !safeName(filepath.Base(path)) {
		return fileSource{}, ""
	}
	return fileSource{path: path, name: filepath.Base(path)}, project
}

// Allow screenshots in the project's designated output folders, never the
// whole .local tree (which can also contain pairing data and build secrets).
func screenshotPath(rel string) bool {
	parts := strings.Split(rel, "/")
	if !(len(parts) == 3 && parts[1] == "share" || len(parts) == 4 && parts[2] == "verified") || parts[0] != ".local" {
		return false
	}
	return slices.Contains([]string{".png", ".jpg", ".jpeg", ".webp", ".gif"}, strings.ToLower(filepath.Ext(rel)))
}

// Root.OpenFile confines path resolution during races. Also reject hidden
// files and symlinks, including the .local directory itself if it is a link.
func openUnder(root, rel string, project os.FileInfo) (*os.File, error) {
	if !filepath.IsAbs(root) || root == "/" || !filepath.IsLocal(rel) {
		return nil, os.ErrPermission
	}
	dir, err := os.OpenRoot(root)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	if project != nil {
		info, err := dir.Stat(".")
		if err != nil {
			return nil, err
		}
		if !os.SameFile(info, project) {
			return nil, os.ErrPermission
		}
	}
	screenshot := project != nil && screenshotPath(rel)
	var part string
	for i, component := range strings.Split(rel, "/") {
		if strings.HasPrefix(component, ".") && !(i == 0 && screenshot) {
			return nil, os.ErrPermission
		}
		part = filepath.Join(part, component)
		info, err := dir.Lstat(part)
		if err != nil {
			return nil, err
		}
		if info.Mode()&os.ModeSymlink != 0 {
			return nil, os.ErrPermission
		}
		// Old replies link to the iPhone app bundle. Only offer its packaged
		// sibling, never enumerate or recursively archive a directory.
		if part == rel && info.IsDir() && project != nil && filepath.Dir(rel) == "dist/iphoneos" && filepath.Ext(rel) == ".app" {
			return openUnder(root, strings.TrimSuffix(rel, ".app")+".ipa", project)
		}
	}
	file, err := dir.OpenFile(rel, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if err == nil && screenshot {
		if _, _, err := image.DecodeConfig(io.NewSectionReader(file, 0, downloadLimit)); err != nil {
			file.Close()
			return nil, os.ErrPermission
		}
	}
	return file, err
}

func (s *Store) openLinked(project, path string) (*os.File, error) {
	for _, part := range strings.Split(path, "/") {
		if part == ".." {
			return nil, os.ErrPermission
		}
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return nil, err
	}
	if strings.HasPrefix(path, "~/") {
		path = filepath.Join(home, path[2:])
	}
	if !filepath.IsAbs(path) {
		if project == "" {
			return nil, os.ErrPermission
		}
		path = filepath.Join(project, path)
	}
	path = filepath.Clean(path)
	private := filepath.Dir(s.file)
	insidePrivate := func(root, name string) bool {
		rel, err := filepath.Rel(strings.ToLower(root), strings.ToLower(name))
		return err == nil && filepath.IsLocal(rel)
	}
	if insidePrivate(private, path) {
		return nil, os.ErrPermission
	}
	// The desktop can cite the registered path, while commands run in the
	// physical directory. Only translate the root, never a child link.
	if project != "" {
		real, info, resolveErr := projectRoot(project)
		for _, root := range []string{project, real} {
			rel, err := filepath.Rel(root, path)
			if err != nil || !filepath.IsLocal(rel) {
				continue
			}
			if resolveErr != nil {
				return nil, resolveErr
			}
			actualPrivate, err := filepath.EvalSymlinks(private)
			if err != nil || insidePrivate(actualPrivate, filepath.Join(real, rel)) {
				return nil, os.ErrPermission
			}
			return openUnder(real, rel, info)
		}
	}
	codexHome := os.Getenv("CODEX_HOME")
	if codexHome == "" {
		codexHome = filepath.Join(home, ".codex")
	}
	roots := []string{filepath.Join(home, "Downloads"), filepath.Join(home, "Desktop"),
		filepath.Join(home, "Documents"), filepath.Join(codexHome, "generated_images"),
		filepath.Join(codexHome, "outputs"), os.TempDir(), "/tmp", "/private/tmp", "/mnt/data"}
	for _, root := range roots {
		rel, err := filepath.Rel(root, path)
		if err == nil && filepath.IsLocal(rel) {
			return openUnder(root, rel, nil)
		}
	}
	return nil, os.ErrPermission
}

func (s *Store) openFile(f fileSource, root string) (*os.File, int64, error) {
	var file *os.File
	var err error
	if f.digest != "" {
		file, err = openUnder(root, f.path, nil)
	} else {
		file, err = s.openLinked(root, f.path)
	}
	if err != nil {
		return nil, 0, err
	}
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() {
		file.Close()
		return nil, 0, os.ErrInvalid
	}
	if f.digest != "" {
		h := sha256.New()
		if info.Size() != f.size || f.size > fileLimit {
			file.Close()
			return nil, 0, os.ErrInvalid
		}
		_, err = io.Copy(h, io.NewSectionReader(file, 0, f.size))
		if err != nil || hex.EncodeToString(h.Sum(nil)) != f.digest {
			file.Close()
			return nil, 0, os.ErrInvalid
		}
	}
	return file, info.Size(), nil
}

var thumbnailSlots = make(chan struct{}, 1)

func thumbnail(w http.ResponseWriter, r *http.Request, src io.ReadSeeker, size int64) {
	select {
	case thumbnailSlots <- struct{}{}:
		defer func() { <-thumbnailSlots }()
	case <-r.Context().Done():
		return
	}
	cfg, kind, err := image.DecodeConfig(src)
	_, seekErr := src.Seek(0, io.SeekStart)
	if seekErr != nil || err != nil || cfg.Width < 1 || cfg.Height < 1 || cfg.Width > 32000000/cfg.Height {
		http.Error(w, "无法生成缩略图", http.StatusUnsupportedMediaType)
		return
	}
	if size <= 256<<10 && max(cfg.Width, cfg.Height) <= 1280 {
		w.Header().Set("Content-Type", "image/"+kind)
		io.CopyN(w, src, size)
		return
	}
	img, _, err := image.Decode(src)
	if err != nil {
		http.Error(w, "无法生成缩略图", http.StatusUnsupportedMediaType)
		return
	}
	long := max(960, cfg.Width, cfg.Height)
	dst := image.NewRGBA(image.Rect(0, 0, max(1, cfg.Width*960/long), max(1, cfg.Height*960/long)))
	draw.Draw(dst, dst.Bounds(), image.White, image.Point{}, draw.Src)
	draw.ApproxBiLinear.Scale(dst, dst.Bounds(), img, img.Bounds(), draw.Over, nil)
	w.Header().Set("Content-Type", "image/jpeg")
	jpeg.Encode(w, dst, &jpeg.Options{Quality: 86})
}

func (s *Store) download(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Codex-Mobile-File-Citations", "1")
	w.Header().Set("X-Codex-Mobile-Visualize", "1")
	q := r.URL.Query()
	ref := q.Get("ref")
	if ref == "" || len(ref) > 80 || q.Get("job") == "" || q.Get("chat") == "" {
		http.Error(w, "无效的文件引用", 400)
		return
	}
	f, root := s.resolveFile(r.Context(), q.Get("chat"), q.Get("job"), ref)
	var src io.ReadSeeker
	var size int64
	if f.encoded != "" {
		data, err := base64.StdEncoding.DecodeString(f.encoded)
		if err == nil {
			src, size = bytes.NewReader(data), int64(len(data))
		}
	} else if f.path != "" {
		file, n, err := s.openFile(f, root)
		// Report actual filesystem denials, never policy rejections or
		// references that failed membership checks.
		var pathErr *os.PathError
		if errors.As(err, &pathErr) && errors.Is(pathErr, os.ErrPermission) {
			http.Error(w, "Mac 未允许读取文件", http.StatusForbidden)
			return
		}
		if err == nil {
			defer file.Close()
			f.name = filepath.Base(file.Name())
			src, size = io.NewSectionReader(file, 0, n), n
		}
	}
	if src == nil {
		http.Error(w, "文件已移动、无权读取或不在允许的目录中", 404)
		return
	}
	if strings.HasPrefix(ref, visualizationPrefix) && size > visualizationLimit {
		http.Error(w, "图表超过 1 MiB", http.StatusRequestEntityTooLarge)
		return
	}
	if size > downloadLimit {
		http.Error(w, "文件超过 128 MiB", http.StatusRequestEntityTooLarge)
		return
	}
	_ = http.NewResponseController(w).SetWriteDeadline(time.Now().Add(3 * time.Minute))
	if q.Get("preview") == "1" {
		thumbnail(w, r, src, size)
		return
	}
	w.Header().Set("Content-Disposition", mime.FormatMediaType("attachment", map[string]string{"filename": f.name}))
	w.Header().Set("Content-Type", "application/octet-stream")
	w.Header().Set("Content-Length", strconv.FormatInt(size, 10))
	io.CopyN(w, src, size)
}
