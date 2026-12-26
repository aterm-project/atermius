// Package headless runs saved desktop and terminal connections without a display.
package headless

import (
	"bytes"
	"context"
	"errors"
	"image"
	"image/jpeg"
	"image/png"
	"io"
)

type Input struct {
	Width   int    `json:"expected_width,omitempty"`
	Height  int    `json:"expected_height,omitempty"`
	Kind    string `json:"kind"`
	X       int    `json:"x"`
	Y       int    `json:"y"`
	Buttons int    `json:"buttons"`
	Key     uint32 `json:"key"`
	Down    bool   `json:"down"`
	Unicode bool   `json:"unicode"`
}

// Calls are serialized per desktop. Close can interrupt a blocked call.
type Desktop interface {
	io.Closer
	Frame(context.Context) (*image.RGBA, uint32, error)
	Send(context.Context, Input) error
}

func validSize(w, h int) bool { return w > 0 && h > 0 && w <= 8192 && h <= 8192 && w*h <= 16777216 }

// Decode only a complete bounded image supplied by an engine. RDP and
// VNC give us BGRX, so never interpret the padding byte as transparency.
func bgrx(line []byte) {
	for i := 0; i < len(line); i += 4 {
		line[i], line[i+2], line[i+3] = line[i+2], line[i], 255
	}
}

func EncodeFrame(img *image.RGBA, format string, maxWidth int) ([]byte, string, int, int, error) {
	if img == nil || !validSize(img.Rect.Dx(), img.Rect.Dy()) || maxWidth < 0 || maxWidth > 8192 {
		return nil, "", 0, 0, errors.New("invalid frame size")
	}
	if maxWidth == 0 {
		maxWidth = 1440
	}
	if maxWidth < img.Rect.Dx() {
		h := max(1, img.Rect.Dy()*maxWidth/img.Rect.Dx())
		dst := image.NewRGBA(image.Rect(0, 0, maxWidth, h))
		for y := 0; y < h; y++ {
			for x := 0; x < maxWidth; x++ {
				dst.SetRGBA(x, y, img.RGBAAt(img.Rect.Min.X+x*img.Rect.Dx()/maxWidth, img.Rect.Min.Y+y*img.Rect.Dy()/h))
			}
		}
		img = dst
	}
	var out bytes.Buffer
	var err error
	switch format {
	case "png":
		err = png.Encode(&out, img)
	case "jpeg", "":
		format = "jpeg"
		err = jpeg.Encode(&out, img, &jpeg.Options{Quality: 85})
	default:
		return nil, "", 0, 0, errors.New("format must be jpeg or png")
	}
	if err == nil && out.Len() > 6<<20 {
		err = errors.New("frame exceeds 6 MiB; reduce max_width or use JPEG")
	}
	if err != nil {
		return nil, "", 0, 0, err
	}
	return out.Bytes(), "image/" + format, img.Rect.Dx(), img.Rect.Dy(), nil
}
