package api

import (
	"github.com/gin-gonic/gin"
)

// LinkRoutes registra o compartilhamento (somente administrador): listar, gerar e revogar links.
func LinkRoutes(v1 *gin.RouterGroup, a *API) {
	b := v1.Group("/boards/:boardId")
	b.GET("/links", a.auth("admin"), a.run(a.listLinks, false))
	b.POST("/links", a.auth("admin"), a.run(a.createLink, false))
	b.DELETE("/links/:linkId", a.auth("admin"), a.run(a.revokeLink, false))
}

func (a *API) listLinks(c *gin.Context) (int, any, error) {
	l, err := a.S.ListLinks(c.Request.Context(), c.Param("boardId"))
	return 200, l, err
}

func (a *API) createLink(c *gin.Context) (int, any, error) {
	body, err := readBody(c)
	if err != nil {
		return 0, nil, err
	}
	link, token, err := a.S.CreateLink(c.Request.Context(), c.Param("boardId"), body["role"], body["label"])
	if err != nil {
		return 0, nil, err
	}
	return 201, gin.H{"link": link, "url": a.baseURL(c) + "/" + token}, nil
}

func (a *API) revokeLink(c *gin.Context) (int, any, error) {
	return 204, nil, a.S.RevokeLink(c.Request.Context(), c.Param("boardId"), c.Param("linkId"))
}
