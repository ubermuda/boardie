package attachments

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"io"
	"runtime/debug"

	"github.com/kovidgoyal/imaging"
	"gocloud.dev/blob"
	_ "golang.org/x/image/webp"
)

const (
	previewSize = 480
	// Larger images need too much memory to open. They just get no preview.
	mostPixels = 40_000_000
)

var pictures = map[string]bool{"image/jpeg": true, "image/png": true, "image/gif": true, "image/webp": true}

// IsPicture says whether browsers can safely show a file of this type.
func IsPicture(mediaType string) bool { return pictures[mediaType] }

// makePreview saves a small version of an image. A file that can't be read as
// one is still a fine attachment.
func (s *Service) makePreview(ctx context.Context, a Attachment, file io.ReadSeeker) (bool, error) {
	if !IsPicture(a.Type) {
		return false, nil
	}
	// One at a time, to keep memory low.
	select {
	case s.turn <- struct{}{}:
	case <-ctx.Done():
		return false, ctx.Err()
	}
	defer func() { <-s.turn }()
	small := shrink(file)
	if small == nil {
		return false, nil
	}
	defer debug.FreeOSMemory()
	return true, s.files.WriteAll(ctx, previewKey(a.Key), small, &blob.WriterOptions{ContentType: "image/jpeg"})
}

func shrink(file io.ReadSeeker) (small []byte) {
	// Broken images shouldn't, but could, crash a decoder.
	defer func() {
		if recover() != nil {
			small = nil
		}
	}()
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	c, _, err := image.DecodeConfig(file)
	if err != nil || c.Width < 1 || c.Height < 1 || c.Width > mostPixels/c.Height {
		return nil
	}
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	img, err := imaging.Decode(file, imaging.AutoOrientation(true), imaging.Backends(imaging.GO_IMAGE))
	if err != nil {
		return nil
	}
	img = imaging.Fit(img, previewSize, previewSize, imaging.Box)
	if !imaging.IsOpaque(img) {
		img = imaging.PasteOntoBackground(img, color.White)
	}
	var b bytes.Buffer
	if imaging.Encode(&b, img, imaging.JPEG, imaging.JPEGQuality(82)) != nil {
		return nil
	}
	return b.Bytes()
}
