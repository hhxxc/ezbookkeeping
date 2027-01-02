package api

import (
	"bytes"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"path"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/llm"
	"github.com/mayswind/ezbookkeeping/pkg/llm/data"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/models"
	"github.com/mayswind/ezbookkeeping/pkg/services"
	"github.com/mayswind/ezbookkeeping/pkg/templates"
	"github.com/mayswind/ezbookkeeping/pkg/utils"
)

const (
	recognitionTaskMaxImagesPerRequest = 9
	recognitionTaskPollInterval        = 2 * time.Second
)

var recognitionTaskWorkerOnce sync.Once

// RecognitionTaskDeleteRequest represents delete request of a recognition task
type RecognitionTaskDeleteRequest struct {
	TaskId int64 `json:"taskId,string" binding:"required,min=1"`
}

// RecognitionTaskMarkImportedRequest represents the final human-confirmed result of an imported task
type RecognitionTaskMarkImportedRequest struct {
	TaskId         int64           `json:"taskId,string" binding:"required,min=1"`
	Transactions   json.RawMessage `json:"transactions"`
	TransactionIds []string        `json:"transactionIds"`
}

// RecognitionTaskReviewRequest represents the user's review note of a recognition task
type RecognitionTaskReviewRequest struct {
	TaskId     int64  `json:"taskId,string" binding:"required,min=1"`
	ReviewNote string `json:"reviewNote"`
}

// RecognitionTaskUndoImportRequest represents request to undo the transactions created by a task import
type RecognitionTaskUndoImportRequest struct {
	TaskId int64 `json:"taskId,string" binding:"required,min=1"`
}

func (a *LargeLanguageModelsApi) isRecognitionTaskEnabled() bool {
	config := a.CurrentConfig()

	if config == nil || !config.TransactionFromAIImageRecognition {
		return false
	}

	if config.AIRecognitionTaskLLMConfig != nil && config.AIRecognitionTaskLLMConfig.LLMProvider != "" {
		return true
	}

	return config.ReceiptImageRecognitionLLMConfig != nil && config.ReceiptImageRecognitionLLMConfig.LLMProvider != ""
}

// RecognitionTaskCreateHandler creates async recognition tasks for uploaded receipt images
func (a *LargeLanguageModelsApi) RecognitionTaskCreateHandler(c *core.WebContext) (any, *errs.Error) {
	if !a.isRecognitionTaskEnabled() {
		return nil, errs.ErrLargeLanguageModelProviderNotEnabled
	}

	uid := c.GetCurrentUid()
	user, err := a.users.GetUserById(c, uid)

	if err != nil {
		if !errs.IsCustomError(err) {
			log.Warnf(c, "[large_language_models.RecognitionTaskCreateHandler] failed to get user for user \"uid:%d\", because %s", uid, err.Error())
		}

		return nil, errs.ErrUserNotFound
	}

	if user.FeatureRestriction.Contains(core.USER_FEATURE_RESTRICTION_TYPE_CREATE_TRANSACTION_FROM_AI_IMAGE_RECOGNITION) {
		return nil, errs.ErrNotPermittedToPerformThisAction
	}

	clientTimezone, err := c.GetClientTimezone()

	if err != nil {
		log.Warnf(c, "[large_language_models.RecognitionTaskCreateHandler] cannot get client timezone, because %s", err.Error())
		return nil, errs.ErrClientTimezoneOffsetInvalid
	}

	form, err := c.MultipartForm()

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskCreateHandler] failed to get multi-part form data for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	imageFiles := form.File["image"]

	if len(imageFiles) < 1 {
		log.Warnf(c, "[large_language_models.RecognitionTaskCreateHandler] there is no image in request for user \"uid:%d\"", uid)
		return nil, errs.ErrNoAIRecognitionImage
	}

	if len(imageFiles) > recognitionTaskMaxImagesPerRequest {
		imageFiles = imageFiles[:recognitionTaskMaxImagesPerRequest]
	}

	source := "manual"

	if values := form.Value["source"]; len(values) > 0 && strings.TrimSpace(values[0]) != "" {
		source = strings.TrimSpace(values[0])
	}

	_, offsetSeconds := time.Now().In(clientTimezone).Zone()
	timezoneOffset := offsetSeconds / 60
	timezoneName := clientTimezone.String()

	config := a.CurrentConfig()
	responses := make([]*models.RecognitionTaskResponse, 0, len(imageFiles))

	for i := 0; i < len(imageFiles); i++ {
		imageFile := imageFiles[i]

		if imageFile.Size < 1 {
			return nil, errs.ErrAIRecognitionImageIsEmpty
		}

		if imageFile.Size > int64(config.MaxAIRecognitionPictureFileSize) {
			return nil, errs.ErrExceedMaxAIRecognitionImageFileSize
		}

		fileExtension := strings.ToLower(utils.GetFileNameExtension(imageFile.Filename))

		if utils.GetImageContentType(fileExtension) == "" {
			return nil, errs.ErrImageTypeNotSupported
		}

		f, openErr := imageFile.Open()

		if openErr != nil {
			log.Errorf(c, "[large_language_models.RecognitionTaskCreateHandler] failed to open image for user \"uid:%d\", because %s", uid, openErr.Error())
			return nil, errs.ErrOperationFailed
		}

		imageData, readErr := io.ReadAll(f)
		_ = f.Close()

		if readErr != nil {
			log.Errorf(c, "[large_language_models.RecognitionTaskCreateHandler] failed to read image for user \"uid:%d\", because %s", uid, readErr.Error())
			return nil, errs.ErrOperationFailed
		}

		task, createErr := services.RecognitionTasks.CreateTask(c, uid, imageData, fileExtension, source, timezoneOffset, timezoneName, c.ClientIP())

		if createErr != nil {
			log.Errorf(c, "[large_language_models.RecognitionTaskCreateHandler] failed to create task for user \"uid:%d\", because %s", uid, createErr.Error())
			return nil, errs.ErrOperationFailed
		}

		responses = append(responses, buildRecognitionTaskResponse(task))
	}

	return responses, nil
}

// RecognitionTaskListHandler returns the recent recognition tasks of current user
func (a *LargeLanguageModelsApi) RecognitionTaskListHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()
	limit := 50

	if value := c.Query("limit"); value != "" {
		if parsed, err := strconv.Atoi(value); err == nil {
			limit = parsed
		}
	}

	tasks, err := services.RecognitionTasks.GetRecentTasks(c, uid, limit)

	if err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskListHandler] failed to get tasks for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	responses := make([]*models.RecognitionTaskResponse, 0, len(tasks))

	for _, task := range tasks {
		responses = append(responses, buildRecognitionTaskResponse(task))
	}

	return responses, nil
}

// RecognitionTaskGetHandler returns one recognition task of current user
func (a *LargeLanguageModelsApi) RecognitionTaskGetHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()
	taskId, err := strconv.ParseInt(c.Query("taskId"), 10, 64)

	if err != nil || taskId <= 0 {
		return nil, errs.ErrParameterInvalid
	}

	task, getErr := services.RecognitionTasks.GetTaskById(c, uid, taskId)

	if getErr != nil {
		if !errs.IsCustomError(getErr) {
			log.Errorf(c, "[large_language_models.RecognitionTaskGetHandler] failed to get task \"%d\" for user \"uid:%d\", because %s", taskId, uid, getErr.Error())
		}

		return nil, errs.ErrParameterInvalid
	}

	return buildRecognitionTaskResponse(task), nil
}

// RecognitionTaskImageHandler returns the uploaded image of one recognition task of current user.
// 走查询参数 token 鉴权（同交易图片），前端可直接用作 <img src>。
func (a *LargeLanguageModelsApi) RecognitionTaskImageHandler(c *core.WebContext) ([]byte, string, *errs.Error) {
	taskId, err := strconv.ParseInt(c.Param("taskId"), 10, 64)

	if err != nil || taskId <= 0 {
		return nil, "", errs.ErrParameterInvalid
	}

	uid := c.GetCurrentUid()
	task, getErr := services.RecognitionTasks.GetTaskById(c, uid, taskId)

	if getErr != nil {
		if !errs.IsCustomError(getErr) {
			log.Errorf(c, "[large_language_models.RecognitionTaskImageHandler] failed to get task \"%d\" for user \"uid:%d\", because %s", taskId, uid, getErr.Error())
		}

		return nil, "", errs.ErrParameterInvalid
	}

	contentType := utils.GetImageContentType(task.ImageExtension)

	if contentType == "" {
		contentType = "image/jpeg"
	}

	imageData, readErr := services.RecognitionTasks.ReadTaskImage(task)

	if readErr != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskImageHandler] failed to read image of task \"%d\" for user \"uid:%d\", because %s", taskId, uid, readErr.Error())
		return nil, "", errs.ErrOperationFailed
	}

	return imageData, contentType, nil
}

// RecognitionTaskDeleteHandler deletes one recognition task of current user
func (a *LargeLanguageModelsApi) RecognitionTaskDeleteHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()

	var req RecognitionTaskDeleteRequest

	if err := c.ShouldBindJSON(&req); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskDeleteHandler] failed to bind request body for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	if err := services.RecognitionTasks.DeleteTask(c, uid, req.TaskId); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskDeleteHandler] failed to delete task \"%d\" for user \"uid:%d\", because %s", req.TaskId, uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	return true, nil
}

// RecognitionTaskMarkImportedHandler saves the final human-confirmed results and created transaction IDs after importing.
func (a *LargeLanguageModelsApi) RecognitionTaskMarkImportedHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()

	var req RecognitionTaskMarkImportedRequest

	if err := c.ShouldBindJSON(&req); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskMarkImportedHandler] failed to bind request body for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	transactionsJson := strings.TrimSpace(string(req.Transactions))

	if transactionsJson == "" {
		transactionsJson = "[]"
	}

	if !json.Valid([]byte(transactionsJson)) {
		return nil, errs.ErrParameterInvalid
	}

	transactionIds := req.TransactionIds

	if transactionIds == nil {
		transactionIds = []string{}
	}

	transactionIdsJson, err := json.Marshal(transactionIds)

	if err != nil {
		return nil, errs.ErrParameterInvalid
	}

	importedCount := int32(len(transactionIds))

	if importedCount == 0 {
		var parsedTransactions []json.RawMessage

		if unmarshalErr := json.Unmarshal([]byte(transactionsJson), &parsedTransactions); unmarshalErr == nil {
			importedCount = int32(len(parsedTransactions))
		}
	}

	if err := services.RecognitionTasks.MarkTaskImported(c, uid, req.TaskId, transactionsJson, string(transactionIdsJson), importedCount); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskMarkImportedHandler] failed to mark task \"%d\" imported for user \"uid:%d\", because %s", req.TaskId, uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	return true, nil
}

// RecognitionTaskReviewHandler saves the user's review note (problem description) for a recognition task.
func (a *LargeLanguageModelsApi) RecognitionTaskReviewHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()

	var req RecognitionTaskReviewRequest

	if err := c.ShouldBindJSON(&req); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskReviewHandler] failed to bind request body for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	if err := services.RecognitionTasks.UpdateTaskReview(c, uid, req.TaskId, req.ReviewNote); err != nil {
		if !errs.IsCustomError(err) {
			log.Errorf(c, "[large_language_models.RecognitionTaskReviewHandler] failed to save review for task \"%d\" user \"uid:%d\", because %s", req.TaskId, uid, err.Error())
		}

		return nil, errs.ErrParameterInvalid
	}

	task, getErr := services.RecognitionTasks.GetTaskById(c, uid, req.TaskId)

	if getErr != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskReviewHandler] failed to get reviewed task \"%d\" for user \"uid:%d\", because %s", req.TaskId, uid, getErr.Error())
		return nil, errs.ErrOperationFailed
	}

	return buildRecognitionTaskResponse(task), nil
}

// RecognitionTaskUndoImportHandler deletes transactions created by a task import and resets its imported state.
func (a *LargeLanguageModelsApi) RecognitionTaskUndoImportHandler(c *core.WebContext) (any, *errs.Error) {
	uid := c.GetCurrentUid()

	var req RecognitionTaskUndoImportRequest

	if err := c.ShouldBindJSON(&req); err != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskUndoImportHandler] failed to bind request body for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrParameterInvalid
	}

	if err := services.RecognitionTasks.UndoTaskImport(c, uid, req.TaskId); err != nil {
		if !errs.IsCustomError(err) {
			log.Errorf(c, "[large_language_models.RecognitionTaskUndoImportHandler] failed to undo import of task \"%d\" for user \"uid:%d\", because %s", req.TaskId, uid, err.Error())
		}

		return nil, errs.ErrOperationFailed
	}

	task, getErr := services.RecognitionTasks.GetTaskById(c, uid, req.TaskId)

	if getErr != nil {
		log.Errorf(c, "[large_language_models.RecognitionTaskUndoImportHandler] failed to get task \"%d\" after undo for user \"uid:%d\", because %s", req.TaskId, uid, getErr.Error())
		return nil, errs.ErrOperationFailed
	}

	return buildRecognitionTaskResponse(task), nil
}

func buildRecognitionTaskResponse(task *models.RecognitionTask) *models.RecognitionTaskResponse {
	var transactions []*models.RecognizedReceiptImageResponse

	if task.Status == models.RECOGNITION_TASK_STATUS_COMPLETED && task.ResultJson != "" {
		_ = json.Unmarshal([]byte(task.ResultJson), &transactions)
	}

	resp := task.ToRecognitionTaskResponse(transactions)
	resp.Progress = computeRecognitionTaskProgress(task)

	return resp
}

func computeRecognitionTaskProgress(task *models.RecognitionTask) uint8 {
	switch task.Status {
	case models.RECOGNITION_TASK_STATUS_COMPLETED, models.RECOGNITION_TASK_STATUS_FAILED:
		return 100
	case models.RECOGNITION_TASK_STATUS_PROCESSING:
		elapsed := time.Now().Unix() - task.StartedUnixTime

		if elapsed < 0 {
			elapsed = 0
		}

		// 15% (just started) approaching 92% asymptotically; local CPU inference usually takes 1-4 minutes.
		progress := 15 + int(77*(1-math.Exp(-float64(elapsed)/90.0)))

		if progress > 92 {
			progress = 92
		}

		if uint8(progress) < task.Progress {
			return task.Progress
		}

		return uint8(progress)
	default:
		if task.Progress > 0 {
			return task.Progress
		}

		return 5
	}
}

// StartRecognitionTaskWorker starts the background worker that processes async recognition tasks.
func StartRecognitionTaskWorker() {
	recognitionTaskWorkerOnce.Do(func() {
		go runRecognitionTaskWorker()
	})
}

func runRecognitionTaskWorker() {
	c := core.NewNullContext()

	if err := services.RecognitionTasks.ResetProcessingTasks(c); err != nil {
		log.Errorf(c, "[recognition_task_worker] failed to reset processing tasks, because %s", err.Error())
	}

	log.Infof(c, "[recognition_task_worker] worker started")

	for {
		task, err := services.RecognitionTasks.ClaimNextPendingTask(c)

		if err != nil {
			log.Errorf(c, "[recognition_task_worker] failed to claim next task, because %s", err.Error())
			time.Sleep(recognitionTaskPollInterval)
			continue
		}

		if task == nil {
			time.Sleep(recognitionTaskPollInterval)
			continue
		}

		processRecognitionTask(task)
	}
}

func processRecognitionTask(task *models.RecognitionTask) {
	c := core.NewNullContext()
	startedAt := time.Now()

	log.Infof(c, "[recognition_task_worker] start task \"%d\" for user \"uid:%d\"", task.TaskId, task.Uid)

	defer func() {
		if r := recover(); r != nil {
			log.Errorf(c, "[recognition_task_worker] task \"%d\" panicked: %v", task.TaskId, r)
			_ = services.RecognitionTasks.FailTask(c, task.TaskId, "识别服务异常")
			sendRecognitionTaskPush(task, false, "识别服务异常")
		}
	}()

	fail := func(message string) {
		log.Warnf(c, "[recognition_task_worker] task \"%d\" failed: %s", task.TaskId, message)
		_ = services.RecognitionTasks.FailTask(c, task.TaskId, message)
		sendRecognitionTaskPush(task, false, message)
	}

	imageData, err := services.RecognitionTasks.ReadTaskImage(task)

	if err != nil {
		fail("原始图片已丢失，请重新上传")
		return
	}

	parseContext, parseCtxErr := LargeLanguageModels.getTransactionParseContext(c, task.Uid)

	if parseCtxErr != nil {
		fail("读取账户/分类配置失败")
		return
	}

	clientTimezone := time.FixedZone("Client Fixed Timezone", int(task.TimezoneOffset)*60)

	if task.TimezoneName != "" {
		if location, loadErr := time.LoadLocation(task.TimezoneName); loadErr == nil && location != nil {
			clientTimezone = location
		}
	}

	systemPrompt, promptErr := LargeLanguageModels.renderTransactionParseSystemPrompt(c, task.Uid, clientTimezone, templates.SYSTEM_PROMPT_RECEIPT_IMAGE_RECOGNITION, parseContext)

	if promptErr != nil {
		fail("生成识别提示词失败")
		return
	}

	config := LargeLanguageModels.CurrentConfig()
	contentType := utils.GetImageContentType(task.ImageExtension)

	if contentType == "" {
		contentType = "image/jpeg"
	}

	llmRequest := &data.LargeLanguageModelRequest{
		Stream:                false,
		SystemPrompt:          systemPrompt,
		UserPrompt:            imageData,
		UserPromptType:        data.LARGE_LANGUAGE_MODEL_REQUEST_PROMPT_TYPE_IMAGE_URL,
		UserPromptContentType: contentType,
	}

	_ = services.RecognitionTasks.UpdateTaskProgress(c, task.TaskId, 20, "AI 识别中")

	var llmResponse *data.LargeLanguageModelTextualResponse

	if config.AIRecognitionTaskLLMConfig != nil && config.AIRecognitionTaskLLMConfig.LLMProvider != "" {
		llmResponse, err = llm.Container.GetJsonResponseByAIRecognitionTaskModel(c, task.Uid, config, llmRequest)
	} else {
		llmResponse, err = llm.Container.GetJsonResponseByReceiptImageRecognitionModel(c, task.Uid, config, llmRequest)
	}

	if err != nil {
		fail(describeRecognitionTaskError(err))
		return
	}

	if llmResponse == nil || len(llmResponse.Content) == 0 || strings.HasPrefix(strings.TrimSpace(llmResponse.Content), "{}") {
		fail("图片中没有识别到交易信息")
		return
	}

	_ = services.RecognitionTasks.UpdateTaskProgress(c, task.TaskId, 85, "整理识别结果")

	results, parseErr := LargeLanguageModels.parseRecognizedTransactionsContent(c, task.Uid, clientTimezone, llmResponse.Content, parseContext)

	if parseErr != nil {
		fail(describeRecognitionTaskError(parseErr))
		return
	}

	resultJson, marshalErr := json.Marshal(results)

	if marshalErr != nil {
		fail("整理识别结果失败")
		return
	}

	if err := services.RecognitionTasks.CompleteTask(c, task.TaskId, string(resultJson), int32(len(results))); err != nil {
		fail("保存识别结果失败")
		return
	}

	log.Infof(c, "[recognition_task_worker] task \"%d\" completed with %d transaction(s) in %s", task.TaskId, len(results), time.Since(startedAt).String())
	sendRecognitionTaskPush(task, true, fmt.Sprintf("已识别 %d 笔交易，点开查看并入账", len(results)))
}

func describeRecognitionTaskError(err error) string {
	if err == nil {
		return "识别失败，请稍后重试"
	}

	if customErr, ok := err.(*errs.Error); ok {
		if customErr.Code() == errs.ErrNoTransactionInformationInImage.Code() {
			return "图片中没有识别到交易信息"
		}

		if customErr.Code() == errs.ErrFailedToRequestRemoteApi.Code() {
			return "本地识别模型未就绪或请求超时，请稍后重试"
		}

		if customErr.Code() == errs.ErrInvalidLLMProvider.Code() {
			return "本地识别模型未配置"
		}

		if customErr.Code() == errs.ErrOperationFailed.Code() {
			return "识别失败，请稍后重试"
		}
	}

	message := strings.TrimSpace(err.Error())

	if message == "" {
		return "识别失败，请稍后重试"
	}

	if len(message) > 200 {
		message = message[:200]
	}

	return message
}

func sendRecognitionTaskPush(task *models.RecognitionTask, success bool, body string) {
	config := LargeLanguageModels.CurrentConfig()

	if config == nil || strings.TrimSpace(config.AIRecognitionTaskBarkURL) == "" {
		return
	}

	title := "识图完成"

	if !success {
		title = "识图失败"
	}

	deepLink := fmt.Sprintf("nestkeep://recognition-task/%d", task.TaskId)

	go func() {
		if err := pushBarkNotification(config.AIRecognitionTaskBarkURL, title, body, deepLink); err != nil {
			log.Warnf(core.NewNullContext(), "[recognition_task_worker] failed to send Bark push for task \"%d\", because %s", task.TaskId, err.Error())
		}
	}()
}

func pushBarkNotification(barkURL string, title string, body string, openURL string) error {
	barkURL = strings.TrimSpace(barkURL)

	if barkURL == "" {
		return nil
	}

	target := strings.TrimRight(barkURL, "/")
	payload := map[string]any{
		"title": title,
		"body":  body,
		"group": "巢记识图",
		"url":   openURL,
	}

	if parsed, err := url.Parse(target); err == nil {
		lastSegment := path.Base(parsed.Path)

		if lastSegment != "push" && lastSegment != "/" && lastSegment != "." && lastSegment != "" {
			payload["device_key"] = lastSegment
			parsed.Path = strings.TrimSuffix(parsed.Path, "/"+lastSegment) + "/push"
			parsed.RawQuery = ""
			target = parsed.String()
		}
	}

	bodyBytes, err := json.Marshal(payload)

	if err != nil {
		return err
	}

	client := &http.Client{Timeout: 10 * time.Second}
	req, err := http.NewRequest("POST", target, bytes.NewReader(bodyBytes))

	if err != nil {
		return err
	}

	req.Header.Set("Content-Type", "application/json")
	resp, err := client.Do(req)

	if err != nil {
		return err
	}

	defer resp.Body.Close()

	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("bark responded with http status %d", resp.StatusCode)
	}

	return nil
}
