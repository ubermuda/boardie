package attachments

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"io"
	"runtime/debug"

	"github.com/kovidgoyal/imaging"
	"gocloud.dev/blob"
	"golang.org/x/image/webp"
)

const (
	previewSize = 480
	// Larger images need too much memory to open. They just get no preview.
	mostPixels = 25_000_000
)

type decoder struct {
	config func(io.Reader) (image.Config, error)
	decode func(io.Reader) (image.Image, error)
}

// pictures are the types that browsers can safely show. Each decoder stops at
// the first frame: all frames of an animation could take gigabytes.
var pictures = map[string]decoder{
	"image/jpeg": {jpeg.DecodeConfig, func(r io.Reader) (image.Image, error) { // turned the right way up
		return imaging.Decode(r, imaging.AutoOrientation(true), imaging.Backends(imaging.GO_IMAGE))
	}},
	"image/png":  {png.DecodeConfig, png.Decode},
	"image/gif":  {gif.DecodeConfig, gif.Decode},
	"image/webp": {webp.DecodeConfig, webp.Decode},
}

func IsPicture(mediaType string) bool { return pictures[mediaType].decode != nil }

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
	small := shrink(file, pictures[a.Type])
	if small == nil {
		return false, nil
	}
	defer debug.FreeOSMemory()
	return true, s.files.WriteAll(ctx, previewKey(a.Key), small, &blob.WriterOptions{ContentType: "image/jpeg"})
}

func shrink(file io.ReadSeeker, d decoder) (small []byte) {
	// Broken images shouldn't, but could, crash a decoder.
	defer func() {
		if recover() != nil {
			small = nil
		}
	}()
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	c, err := d.config(file)
	if err != nil || c.Width < 1 || c.Height < 1 || c.Width > mostPixels/c.Height {
		return nil
	}
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	img, err := d.decode(file)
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
