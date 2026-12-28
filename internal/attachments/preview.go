package attachments

import (
	"bufio"
	"bytes"
	"context"
	"encoding/binary"
	"errors"
	"image"
	"image/color"
	"image/gif"
	"image/jpeg"
	"image/png"
	"io"
	"net/http"
	"runtime/debug"

	"github.com/kovidgoyal/imaging"
	"github.com/kovidgoyal/imaging/exif"
	"github.com/kovidgoyal/imaging/prism/meta"
	"gocloud.dev/blob"
	"golang.org/x/image/webp"

	"github.com/ubermuda/boardie/internal/core"
	"github.com/ubermuda/boardie/internal/room"
)

const (
	previewSize = 480
	mostPixels  = 25_000_000
	// Opening an image also takes a few of its rows. No JPEG or GIF can be wider than this.
	mostSide = 65_535
	// Images that need more to open just get no preview.
	mostMemory = 60 << 20
)

type decoder struct {
	// needs returns the size of an image, and the bytes it takes to open it.
	needs func(io.ReadSeeker) (c image.Config, bytes int, err error)
	// decode returns the image, small enough for a preview.
	decode func(io.Reader) (image.Image, error)
}

// pictures are the types that browsers can safely show. Each decoder stops at
// the first frame: all frames of an animation could take gigabytes.
var pictures = map[string]decoder{
	"image/jpeg": {photoNeeds, photo},
	"image/png":  {pngNeeds, turnedPNG},
	"image/gif":  {perPixel(gif.DecodeConfig, func(color.Model) int { return 2 }), small(gif.Decode)},
	"image/webp": {perPixel(webp.DecodeConfig, func(m color.Model) int {
		switch m {
		case color.YCbCrModel:
			return 2
		case color.NYCbCrAModel: // what is see-through is an image of its own
			return 7
		}
		return 5
	}), small(webp.Decode)},
}

func fit(img image.Image) image.Image {
	return imaging.Fit(img, previewSize, previewSize, imaging.Box)
}

func small(decode func(io.Reader) (image.Image, error)) func(io.Reader) (image.Image, error) {
	return func(r io.Reader) (image.Image, error) {
		img, err := decode(r)
		if err != nil {
			return nil, err
		}
		return fit(img), nil
	}
}

func perPixel(config func(io.Reader) (image.Config, error), n func(color.Model) int) func(io.ReadSeeker) (image.Config, int, error) {
	return func(r io.ReadSeeker) (image.Config, int, error) {
		c, err := config(r)
		return c, c.Width * c.Height * n(c.ColorModel), err
	}
}

func pngNeeds(r io.ReadSeeker) (image.Config, int, error) {
	c, n, err := perPixel(png.DecodeConfig, func(m color.Model) int {
		switch m {
		case color.Gray16Model, color.RGBA64Model, color.NRGBA64Model:
			return 8
		case color.GrayModel, color.RGBAModel, color.NRGBAModel: // gray that is see-through opens in color
			return 4
		}
		return 1 // a palette
	})(r)
	if err != nil {
		return c, 0, err
	}
	// An interlaced one is put together from seven others.
	var interlaced [1]byte
	if _, err := r.Seek(28, io.SeekStart); err != nil {
		return c, 0, err
	}
	if _, err := io.ReadFull(r, interlaced[:]); err != nil {
		return c, 0, err
	}
	if interlaced[0] != 0 {
		n *= 2
	}
	return c, n, nil
}

// turnedPNG also turns a photo that was saved as a PNG with the direction still in
// it. Browsers turn the original, so the small version has to match.
func turnedPNG(r io.Reader) (image.Image, error) {
	var start bytes.Buffer
	way := pngExif(io.TeeReader(io.LimitReader(r, mostStart), &start))
	img, err := png.Decode(io.MultiReader(&start, r))
	if err != nil {
		return nil, err
	}
	return upright(fit(img), way), nil
}

// mostStart is how much of a PNG is searched for its direction. It is in front of the image.
const mostStart = 1 << 20

// pngExif returns nil when there is none before the image itself.
func pngExif(r io.Reader) *exif.Exif {
	if _, err := io.CopyN(io.Discard, r, 8); err != nil { // the signature
		return nil
	}
	for {
		var head [8]byte // the length and the name of a chunk
		if _, err := io.ReadFull(r, head[:]); err != nil {
			return nil
		}
		length := int64(binary.BigEndian.Uint32(head[:4]))
		switch string(head[4:]) {
		case "eXIf":
			data, err := io.ReadAll(io.LimitReader(r, length))
			if err != nil {
				return nil
			}
			e, _ := exif.Decode(data) // without it, the image stays as it is
			return e
		case "IDAT":
			return nil
		}
		if _, err := io.CopyN(io.Discard, r, length+4); err != nil { // with its checksum
			return nil
		}
	}
}

func photoNeeds(r io.ReadSeeker) (image.Config, int, error) {
	c, err := jpeg.DecodeConfig(r)
	if err != nil {
		return c, 0, err
	}
	samples, progressive, err := frame(r)
	if err != nil {
		return c, 0, err
	}
	pixels := c.Width * c.Height
	n := int(samples * float64(pixels))
	if progressive {
		n *= 5 // it also keeps 4 bytes for each sample until the end
	}
	switch c.ColorModel {
	case color.CMYKModel:
		n += 8 * pixels
	case color.RGBAModel:
		n += 4 * pixels
	}
	return c, n, nil
}

var errNoFrame = errors.New("this JPEG has no frame")

// frame reads what the header of a JPEG says about how it is stored: the samples
// for each pixel, over all colors, and whether it is progressive.
func frame(r io.ReadSeeker) (samples float64, progressive bool, err error) {
	if _, err := r.Seek(2, io.SeekStart); err != nil {
		return 0, false, err
	}
	in := bufio.NewReader(r)
	for {
		b, err := in.ReadByte()
		if err != nil {
			return 0, false, err
		}
		if b != 0xff {
			continue
		}
		for b == 0xff {
			if b, err = in.ReadByte(); err != nil {
				return 0, false, err
			}
		}
		if b == 0 || b == 1 || b >= 0xd0 && b <= 0xd7 { // these have no length
			continue
		}
		var size [2]byte
		if _, err := io.ReadFull(in, size[:]); err != nil {
			return 0, false, err
		}
		length := int(binary.BigEndian.Uint16(size[:])) - 2
		if length < 0 || b == 0xda { // the image itself starts
			return 0, false, errNoFrame
		}
		if b < 0xc0 || b > 0xc2 {
			if _, err := in.Discard(length); err != nil {
				return 0, false, err
			}
			continue
		}
		head := make([]byte, length)
		if _, err := io.ReadFull(in, head); err != nil {
			return 0, false, err
		}
		// Precision, height, width, the number of colors, and three bytes for each.
		if length < 6 || length < 6+3*int(head[5]) || head[5] == 0 {
			return 0, false, errNoFrame
		}
		all, most := 0, 0
		for i := range int(head[5]) {
			each := head[6+3*i+1]
			n := int(each>>4) * int(each&15)
			all, most = all+n, max(most, n)
		}
		if most == 0 {
			return 0, false, errNoFrame
		}
		return float64(all) / float64(most), b == 0xc2, nil
	}
}

// photo makes the image small before it puts the colors and the direction right.
// That gives the same, and needs no second copy of all of it.
func photo(r io.Reader) (image.Image, error) {
	all, _, err := imaging.DecodeAll(r, imaging.AutoOrientation(false), imaging.ColorSpace(imaging.NO_CHANGE_OF_COLORSPACE), imaging.Backends(imaging.GO_IMAGE))
	if err != nil {
		return nil, err
	}
	img, about := all.SingleFrame(), all.Metadata
	var way *exif.Exif
	if about != nil {
		way, _ = about.Exif() // without it, the photo stays as it is
	}
	if _, four := img.(*image.CMYK); four {
		// Its profile is for four colors, and a small image has three.
		return upright(fit(standard(img, about)), way), nil
	}
	return upright(standard(fit(img), about), way), nil
}

// standard brings the colors to what browsers expect.
func standard(img image.Image, about *meta.Data) image.Image {
	if about == nil {
		return img
	}
	p, err := about.ICCProfile()
	if err != nil || p == nil {
		return img
	}
	if better, err := imaging.ConvertToSRGB(p, imaging.Relative, true, img); err == nil {
		return better
	}
	return img
}

// upright turns an image the way that the camera was held.
func upright(img image.Image, e *exif.Exif) image.Image {
	if e == nil {
		return img
	}
	tag, err := e.Get(exif.Orientation)
	if err != nil {
		return img
	}
	switch way, _ := tag.Int(0); way {
	case 2:
		return imaging.FlipH(img)
	case 3:
		return imaging.Rotate180(img)
	case 4:
		return imaging.FlipV(img)
	case 5:
		return imaging.Transpose(img)
	case 6:
		return imaging.Rotate270(img)
	case 7:
		return imaging.Transverse(img)
	case 8:
		return imaging.Rotate90(img)
	}
	return img
}

func IsPicture(mediaType string) bool { return pictures[mediaType].decode != nil }

// makePreview saves a small version of an image. A file that can't be read as
// one is still a fine attachment.
func (s *Service) makePreview(ctx context.Context, a Attachment, file io.ReadSeeker) (bool, error) {
	if !IsPicture(a.Type) {
		return false, nil
	}
	done, err := s.wait(ctx)
	if err != nil {
		return false, err
	}
	defer done()
	small := shrink(file, pictures[a.Type], nil)
	if small == nil {
		return false, nil
	}
	return true, s.files.WriteAll(ctx, previewKey(a.Key), small, &blob.WriterOptions{ContentType: "image/jpeg"})
}

// shrink returns nil when it can't. then is optional, and changes the small image.
func shrink(file io.ReadSeeker, d decoder, then func(image.Image) image.Image) (preview []byte) {
	// Broken images shouldn't, but could, crash a decoder.
	defer func() {
		if recover() != nil {
			preview = nil
		}
	}()
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	c, memory, err := d.needs(file)
	if err != nil || c.Width < 1 || c.Height < 1 || max(c.Width, c.Height) > mostSide || c.Width > mostPixels/c.Height || memory > mostMemory {
		return nil
	}
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return nil
	}
	img, err := d.decode(file)
	if err != nil {
		return nil
	}
	if then != nil {
		img = then(img)
	}
	if !imaging.IsOpaque(img) {
		img = imaging.PasteOntoBackground(img, color.White)
	}
	var b bytes.Buffer
	if imaging.Encode(&b, img, imaging.JPEG, imaging.JPEGQuality(82)) != nil {
		return nil
	}
	return b.Bytes()
}

// faceSize is enough for the largest circle that shows somebody.
const faceSize = 208

// Square makes a small square version of a picture, from its middle.
func (s *Service) Square(ctx context.Context, file io.ReadSeeker) ([]byte, error) {
	head := make([]byte, 512)
	n, err := io.ReadFull(file, head)
	if err != nil && !errors.Is(err, io.EOF) && !errors.Is(err, io.ErrUnexpectedEOF) {
		return nil, err
	}
	d, ok := pictures[http.DetectContentType(head[:n])]
	if !ok {
		return nil, core.Invalid("That isn’t a picture that Boardie can show. Choose a PNG, JPEG, GIF, or WebP file.")
	}
	done, err := s.wait(ctx)
	if err != nil {
		return nil, err
	}
	defer done()
	b := shrink(file, d, func(img image.Image) image.Image {
		// Cut first: a narrow image would get huge if it was made as high as a face.
		side := min(img.Bounds().Dx(), img.Bounds().Dy())
		return imaging.Resize(imaging.CropCenter(img, side, side), faceSize, faceSize, imaging.Lanczos)
	})
	if b == nil {
		return nil, core.Invalid("That picture can’t be opened. Try another one, or a smaller one.")
	}
	return b, nil
}

// wait lets one picture be opened at a time, to keep memory low.
func (s *Service) wait(ctx context.Context) (done func(), err error) {
	a, err := core.ActorFrom(ctx)
	if err != nil {
		return nil, err
	}
	leave, err := s.mine.Enter(ctx, room.Whose(a), 1)
	if err != nil {
		return nil, err
	}
	select {
	case s.turn <- struct{}{}:
		return func() { debug.FreeOSMemory(); <-s.turn; leave() }, nil
	case <-ctx.Done():
		leave()
		return nil, ctx.Err()
	}
}
