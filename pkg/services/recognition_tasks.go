package services

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"github.com/mayswind/ezbookkeeping/pkg/core"
	"github.com/mayswind/ezbookkeeping/pkg/datastore"
	"github.com/mayswind/ezbookkeeping/pkg/errs"
	"github.com/mayswind/ezbookkeeping/pkg/log"
	"github.com/mayswind/ezbookkeeping/pkg/models"
	"github.com/mayswind/ezbookkeeping/pkg/settings"
	"github.com/mayswind/ezbookkeeping/pkg/uuid"
)

const (
	recognitionTaskStorageDirName = "recognition_tasks"
	recognitionTaskMaxListCount   = 100
	recognitionTaskDefaultList    = 50
)

// RecognitionTaskService represents async AI receipt recognition task service
type RecognitionTaskService struct {
	ServiceUsingDB
	ServiceUsingConfig
	ServiceUsingUuid
}

// Initialize a recognition task service singleton instance
var (
	RecognitionTasks = &RecognitionTaskService{
		ServiceUsingDB: ServiceUsingDB{
			container: datastore.Container,
		},
		ServiceUsingConfig: ServiceUsingConfig{
			container: settings.Container,
		},
		ServiceUsingUuid: ServiceUsingUuid{
			container: uuid.Container,
		},
	}
)

func (s *RecognitionTaskService) getTaskImagePath(task *models.RecognitionTask) string {
	return filepath.Join(s.CurrentConfig().LocalFileSystemPath, recognitionTaskStorageDirName, fmt.Sprintf("%d.%s", task.TaskId, task.ImageExtension))
}

// CreateTask creates a new pending recognition task and saves its image to the local storage.
func (s *RecognitionTaskService) CreateTask(c core.Context, uid int64, imageData []byte, fileExtension string, source string, timezoneOffset int, timezoneName string, clientIp string) (*models.RecognitionTask, error) {
	if uid <= 0 {
		return nil, errs.ErrUserIdInvalid
	}

	now := time.Now().Unix()
	taskId := s.GenerateUuid(uuid.UUID_TYPE_RECOGNITION_TASK)

	if taskId <= 0 {
		return nil, errs.ErrOperationFailed
	}

	task := &models.RecognitionTask{
		TaskId:            taskId,
		Uid:               uid,
		Deleted:           false,
		Status:            models.RECOGNITION_TASK_STATUS_PENDING,
		Progress:          5,
		ProgressText:      "排队中",
		Source:            source,
		ImageExtension:    fileExtension,
		TimezoneOffset:    int16(timezoneOffset),
		TimezoneName:      timezoneName,
		ClientIp:          clientIp,
		CreatedUnixTime:   now,
		UpdatedUnixTime:   now,
		StartedUnixTime:   0,
		CompletedUnixTime: 0,
	}

	imagePath := s.getTaskImagePath(task)

	if err := os.MkdirAll(filepath.Dir(imagePath), 0755); err != nil {
		log.Errorf(c, "[recognition_tasks.CreateTask] failed to create image directory for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	if err := os.WriteFile(imagePath, imageData, 0644); err != nil {
		log.Errorf(c, "[recognition_tasks.CreateTask] failed to save image for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	if _, err := s.UserDataDB(uid).NewSession(c).Insert(task); err != nil {
		_ = os.Remove(imagePath)
		log.Errorf(c, "[recognition_tasks.CreateTask] failed to insert task for user \"uid:%d\", because %s", uid, err.Error())
		return nil, errs.ErrOperationFailed
	}

	return task, nil
}

// GetTaskById returns a recognition task by task id for the user.
func (s *RecognitionTaskService) GetTaskById(c core.Context, uid int64, taskId int64) (*models.RecognitionTask, error) {
	if uid <= 0 {
		return nil, errs.ErrUserIdInvalid
	}

	if taskId <= 0 {
		return nil, errs.ErrParameterInvalid
	}

	task := &models.RecognitionTask{}
	has, err := s.UserDataDB(uid).NewSession(c).Where("uid=? AND deleted=? AND task_id=?", uid, false, taskId).Get(task)

	if err != nil {
		return nil, err
	} else if !has {
		return nil, errs.ErrParameterInvalid
	}

	return task, nil
}

// GetRecentTasks returns recent recognition tasks of the user, newest first.
func (s *RecognitionTaskService) GetRecentTasks(c core.Context, uid int64, limit int) ([]*models.RecognitionTask, error) {
	if uid <= 0 {
		return nil, errs.ErrUserIdInvalid
	}

	if limit <= 0 {
		limit = recognitionTaskDefaultList
	} else if limit > recognitionTaskMaxListCount {
		limit = recognitionTaskMaxListCount
	}

	var tasks []*models.RecognitionTask
	err := s.UserDataDB(uid).NewSession(c).Where("uid=? AND deleted=?", uid, false).OrderBy("created_unix_time desc, task_id desc").Limit(limit).Find(&tasks)

	return tasks, err
}

// ResetProcessingTasks requeues tasks that were being processed when the server stopped.
func (s *RecognitionTaskService) ResetProcessingTasks(c core.Context) error {
	updateModel := &models.RecognitionTask{
		Status:       models.RECOGNITION_TASK_STATUS_PENDING,
		Progress:     5,
		ProgressText: "排队中",
	}

	_, err := s.UserDataDB(0).NewSession(c).Cols("status", "progress", "progress_text").Where("status=? AND deleted=?", models.RECOGNITION_TASK_STATUS_PROCESSING, false).Update(updateModel)
	return err
}

// ClaimNextPendingTask claims the next pending task for processing. Returns nil if no pending task exists.
// 排队顺序：截图自动入队的任务优先级最高，其余任务按创建时间 FIFO。
func (s *RecognitionTaskService) ClaimNextPendingTask(c core.Context) (*models.RecognitionTask, error) {
	task := &models.RecognitionTask{}
	has, err := s.UserDataDB(0).NewSession(c).Where("status=? AND deleted=?", models.RECOGNITION_TASK_STATUS_PENDING, false).
		OrderBy("CASE WHEN source='screenshot' THEN 0 ELSE 1 END asc, created_unix_time asc, task_id asc").Get(task)

	if err != nil || !has {
		return nil, err
	}

	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Status:          models.RECOGNITION_TASK_STATUS_PROCESSING,
		Progress:        15,
		ProgressText:    "AI 识别中",
		StartedUnixTime: now,
		UpdatedUnixTime: now,
	}

	updatedRows, err := s.UserDataDB(0).NewSession(c).Cols("status", "progress", "progress_text", "started_unix_time", "updated_unix_time").
		Where("task_id=? AND status=? AND deleted=?", task.TaskId, models.RECOGNITION_TASK_STATUS_PENDING, false).Update(updateModel)

	if err != nil {
		return nil, err
	} else if updatedRows < 1 {
		return nil, nil
	}

	task.Status = updateModel.Status
	task.Progress = updateModel.Progress
	task.ProgressText = updateModel.ProgressText
	task.StartedUnixTime = now
	task.UpdatedUnixTime = now

	return task, nil
}

// UpdateTaskProgress updates the progress of a processing task.
func (s *RecognitionTaskService) UpdateTaskProgress(c core.Context, taskId int64, progress uint8, progressText string) error {
	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Progress:        progress,
		ProgressText:    progressText,
		UpdatedUnixTime: now,
	}

	_, err := s.UserDataDB(0).NewSession(c).Cols("progress", "progress_text", "updated_unix_time").Where("task_id=? AND deleted=?", taskId, false).Update(updateModel)
	return err
}

// CompleteTask marks a task as completed with the recognition result JSON.
func (s *RecognitionTaskService) CompleteTask(c core.Context, taskId int64, resultJson string, resultCount int32) error {
	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Status:            models.RECOGNITION_TASK_STATUS_COMPLETED,
		Progress:          100,
		ProgressText:      "识别完成",
		ResultJson:        resultJson,
		ResultCount:       resultCount,
		ErrorMessage:      "",
		CompletedUnixTime: now,
		UpdatedUnixTime:   now,
	}

	_, err := s.UserDataDB(0).NewSession(c).Cols("status", "progress", "progress_text", "result_json", "result_count", "error_message", "completed_unix_time", "updated_unix_time").Where("task_id=? AND deleted=?", taskId, false).Update(updateModel)
	return err
}

// FailTask marks a task as failed with an error message.
func (s *RecognitionTaskService) FailTask(c core.Context, taskId int64, errorMessage string) error {
	now := time.Now().Unix()

	if len(errorMessage) > 250 {
		errorMessage = errorMessage[:250]
	}

	updateModel := &models.RecognitionTask{
		Status:            models.RECOGNITION_TASK_STATUS_FAILED,
		Progress:          100,
		ProgressText:      "识别失败",
		ErrorMessage:      errorMessage,
		CompletedUnixTime: now,
		UpdatedUnixTime:   now,
	}

	_, err := s.UserDataDB(0).NewSession(c).Cols("status", "progress", "progress_text", "error_message", "completed_unix_time", "updated_unix_time").Where("task_id=? AND deleted=?", taskId, false).Update(updateModel)
	return err
}

// DeleteTask soft deletes a task. The stored image file is intentionally kept on disk
// (logical delete only) so uploaded images remain available as training material.
func (s *RecognitionTaskService) DeleteTask(c core.Context, uid int64, taskId int64) error {
	_, err := s.GetTaskById(c, uid, taskId)

	if err != nil {
		return err
	}

	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Deleted:         true,
		DeletedUnixTime: now,
		UpdatedUnixTime: now,
	}

	updatedRows, err := s.UserDataDB(uid).NewSession(c).Cols("deleted", "deleted_unix_time", "updated_unix_time").Where("uid=? AND task_id=? AND deleted=?", uid, taskId, false).Update(updateModel)

	if err != nil {
		return err
	} else if updatedRows < 1 {
		return errs.ErrParameterInvalid
	}

	// Logical delete only: keep the image file for training material.
	return nil
}

// MarkTaskImported saves the human-confirmed final transactions and created transaction IDs of a task.
func (s *RecognitionTaskService) MarkTaskImported(c core.Context, uid int64, taskId int64, finalResultJson string, transactionIdsJson string, importedCount int32) error {
	if _, err := s.GetTaskById(c, uid, taskId); err != nil {
		return err
	}

	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Imported:         true,
		ImportedCount:    importedCount,
		FinalResultJson:  finalResultJson,
		TransactionIds:   transactionIdsJson,
		ImportedUnixTime: now,
		ImportUndone:     false,
		UpdatedUnixTime:  now,
	}

	_, err := s.UserDataDB(uid).NewSession(c).Cols("imported", "imported_count", "final_result_json", "transaction_ids", "imported_unix_time", "import_undone", "updated_unix_time").
		Where("uid=? AND task_id=? AND deleted=?", uid, taskId, false).Update(updateModel)

	return err
}

// UndoTaskImport deletes the transactions created by the task import and resets the task's imported state.
// Task image/result/review note are kept; import_undone prevents client auto-import from re-adding immediately.
func (s *RecognitionTaskService) UndoTaskImport(c core.Context, uid int64, taskId int64) error {
	task, err := s.GetTaskById(c, uid, taskId)

	if err != nil {
		return err
	}

	var transactionIds []string

	if raw := strings.TrimSpace(task.TransactionIds); raw != "" {
		if jsonErr := json.Unmarshal([]byte(raw), &transactionIds); jsonErr != nil {
			return errs.ErrOperationFailed
		}
	}

	for _, idStr := range transactionIds {
		id, parseErr := strconv.ParseInt(strings.TrimSpace(idStr), 10, 64)

		if parseErr != nil || id <= 0 {
			continue
		}

		deleteErr := Transactions.DeleteTransaction(c, uid, id)

		if deleteErr != nil && !errors.Is(deleteErr, errs.ErrTransactionNotFound) {
			return deleteErr
		}
	}

	now := time.Now().Unix()
	updateModel := &models.RecognitionTask{
		Imported:         false,
		ImportedCount:    0,
		FinalResultJson:  "",
		TransactionIds:   "",
		ImportedUnixTime: 0,
		ImportUndone:     true,
		UpdatedUnixTime:  now,
	}

	_, err = s.UserDataDB(uid).NewSession(c).Cols("imported", "imported_count", "final_result_json", "transaction_ids", "imported_unix_time", "import_undone", "updated_unix_time").
		Where("uid=? AND task_id=? AND deleted=?", uid, taskId, false).Update(updateModel)

	return err
}

// UpdateTaskReview saves the user's review note for a recognition task.
// 空批注表示清除批注（reviewed 置回 false）。
func (s *RecognitionTaskService) UpdateTaskReview(c core.Context, uid int64, taskId int64, note string) error {
	if uid <= 0 {
		return errs.ErrUserIdInvalid
	}

	if taskId <= 0 {
		return errs.ErrParameterInvalid
	}

	note = strings.TrimSpace(note)

	if runes := []rune(note); len(runes) > 2000 {
		note = string(runes[:2000])
	}

	now := time.Now().Unix()
	reviewed := note != ""
	updateModel := &models.RecognitionTask{
		ReviewNote:       note,
		Reviewed:         reviewed,
		ReviewedUnixTime: 0,
		UpdatedUnixTime:  now,
	}

	if reviewed {
		updateModel.ReviewedUnixTime = now
	}

	updatedRows, err := s.UserDataDB(uid).NewSession(c).Cols("review_note", "reviewed", "reviewed_unix_time", "updated_unix_time").
		Where("uid=? AND deleted=? AND task_id=?", uid, false, taskId).Update(updateModel)

	if err != nil {
		return err
	} else if updatedRows < 1 {
		return errs.ErrParameterInvalid
	}

	return nil
}

// ReadTaskImage returns the stored image data of a task.
func (s *RecognitionTaskService) ReadTaskImage(task *models.RecognitionTask) ([]byte, error) {
	return os.ReadFile(s.getTaskImagePath(task))
}
