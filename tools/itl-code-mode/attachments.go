package main

import (
	"encoding/json"
	"strings"

	"github.com/modelcontextprotocol/go-sdk/mcp"
)

// Images are native MCP blocks. The JS worker only sees metadata, never a
// second copy of the binary in ticket fields. Forward only explicitly selected
// images from a successful call, in stable call order and within one budget.
const maxImageBytes = 2 << 20
const maxImages = 4

type imageBlock struct {
	kind string
	data []byte
}

func omitEncodedImages(v any) {
	switch value := v.(type) {
	case map[string]any:
		delete(value, "content_base64")
		for _, child := range value {
			omitEncodedImages(child)
		}
	case []any:
		for _, child := range value {
			omitEncodedImages(child)
		}
	}
}

func providerResult(result *mcp.CallToolResult) reply {
	var images []imageBlock
	var texts []string
	var total int
	for _, c := range result.Content {
		switch item := c.(type) {
		case *mcp.TextContent:
			texts = append(texts, item.Text)
		case *mcp.ImageContent:
			switch item.MIMEType {
			case "image/jpeg", "image/png", "image/webp", "image/gif":
			default:
				return reply{Error: "unhandled image type"}
			}
			total += len(item.Data)
			if total > maxImageBytes || len(item.Data) == 0 || len(images) >= maxImages {
				return reply{Error: "image limit"}
			}
			images = append(images, imageBlock{item.MIMEType, item.Data})
		default:
			return reply{Error: "unhandled content type"}
		}
	}
	var data any
	switch {
	case result.StructuredContent != nil:
		data = result.StructuredContent
	case len(texts) > 0:
		text := strings.Join(texts, "\n")
		if len(texts) == 1 && json.Valid([]byte(text)) {
			if len(images) == 0 {
				return reply{Value: json.RawMessage(text)}
			}
			if json.Unmarshal([]byte(text), &data) != nil {
				return reply{Error: "invalid response"}
			}
		} else {
			data = text
		}
	case len(images) > 0:
		data = Object{"images": len(images)}
	default:
		return reply{Error: "missing result"}
	}
	if len(images) > 0 {
		omitEncodedImages(data)
	}
	raw, e := json.Marshal(data)
	if e != nil {
		return reply{Error: "invalid result"}
	}
	return reply{Value: raw, images: images}
}
func keepImages(report *Report, o *Outcome, requested bool, images []imageBlock) {
	o.AvailableImages = len(images)
	if !requested || o.Status != "returned" {
		return
	}
	for _, image := range images {
		if len(report.images) >= maxImages || report.imageBytes+len(image.data) > maxImageBytes {
			o.Truncated = true
			o.Status = "partial"
			o.Reason = "image budget reached: request the missing attachment alone"
			return
		}
		report.images = append(report.images, image)
		report.imageBytes += len(image.data)
		o.ReturnedImages++
	}
}
func response(r Report) (*mcp.CallToolResult, any, error) {
	if len(r.images) == 0 {
		return nil, r, nil
	}
	body, e := json.Marshal(r)
	if e != nil {
		return nil, nil, e
	}
	blocks := []mcp.Content{&mcp.TextContent{Text: string(body)}}
	for _, img := range r.images {
		blocks = append(blocks, &mcp.ImageContent{MIMEType: img.kind, Data: img.data})
	}
	return &mcp.CallToolResult{Content: blocks}, r, nil
}
